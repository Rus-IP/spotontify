#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "SGRBridges.h"
#import "SGRPalette.h"
#import "SGRRestyle.h"
#import "SGRTokens.h"
#import "SGRPlayingRow.h"

static NSString *const kTrackURIPrefix = @"spotify:track:";
static NSString *const kMenuButtonPrefix = @"Components.UI.ContextMenuButton-";
static NSString *const kEqAnimKey = @"sg.eq.bounce";

static char kMoreBtnKey;
static char kRowStateKey;
static char kConcealedFlagKey;

#pragma mark - equalizer view (Core Animation only)

@interface SGREqualizerView : UIView
@property (nonatomic, strong) UIColor *barColor;
@property (nonatomic) BOOL paused;
@property (nonatomic) CGFloat barWidth;
@property (nonatomic) CGFloat barGap;
- (void)updateAnimation;
@end

static NSHashTable<SGREqualizerView *> *sg_activeEqualizers;
static BOOL sg_inBackground;

@implementation SGREqualizerView {
    NSArray<CALayer *> *_bars;
    BOOL _animating;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    _barWidth = 2.6;
    _barGap = 2.0;
    _barColor = UIColor.whiteColor;
    NSMutableArray<CALayer *> *bars = [NSMutableArray arrayWithCapacity:3];
    for (int i = 0; i < 3; i++) {
        CALayer *bar = [CALayer layer];
        bar.anchorPoint = CGPointMake(0.5, 1.0);
        bar.backgroundColor = _barColor.CGColor;
        [self.layer addSublayer:bar];
        [bars addObject:bar];
    }
    _bars = bars;
    if (!sg_activeEqualizers) sg_activeEqualizers = [NSHashTable weakObjectsHashTable];
    [sg_activeEqualizers addObject:self];
    return self;
}

- (void)setBarColor:(UIColor *)barColor {
    if (!barColor || [_barColor isEqual:barColor]) return;
    _barColor = barColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *bar in _bars) bar.backgroundColor = barColor.CGColor;
    [CATransaction commit];
}

- (void)setPaused:(BOOL)paused {
    if (_paused == paused) return;
    _paused = paused;
    [self updateAnimation];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    CGFloat totalW = 3 * _barWidth + 2 * _barGap;
    CGFloat x0 = (size.width - totalW) * 0.5;
    CGFloat radius = _barWidth * 0.45;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _bars.count; i++) {
        CALayer *bar = _bars[i];
        bar.cornerRadius = radius;
        bar.bounds = CGRectMake(0, 0, _barWidth, size.height);
        bar.position = CGPointMake(x0 + i * (_barWidth + _barGap) + _barWidth * 0.5, size.height);
    }
    [CATransaction commit];
    [self updateAnimation];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self updateAnimation];
}

- (void)setHidden:(BOOL)hidden {
    [super setHidden:hidden];
    [self updateAnimation];
}

- (void)updateAnimation {
    BOOL shouldAnimate = !self.hidden && self.window != nil && !_paused && !sg_inBackground && !SGRReduceMotion();
    if (!shouldAnimate) {
        static const CGFloat pausedScales[3] = {0.32, 0.32, 0.32};
        static const CGFloat stillScales[3] = {0.55, 0.92, 0.70};
        const CGFloat *scales = _paused ? pausedScales : stillScales;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (NSUInteger i = 0; i < _bars.count; i++) {
            CALayer *bar = _bars[i];
            [bar removeAnimationForKey:kEqAnimKey];
            bar.transform = CATransform3DMakeScale(1, scales[i], 1);
        }
        [CATransaction commit];
        _animating = NO;
        return;
    }
    if (_animating && [_bars.firstObject animationForKey:kEqAnimKey]) return;
    static const double durations[3] = {0.85, 0.72, 0.94};
    NSArray<NSArray<NSNumber *> *> *values = @[
        @[@0.38, @0.92, @0.55, @0.38],
        @[@0.95, @0.35, @0.78, @0.95],
        @[@0.58, @0.28, @0.88, @0.58],
    ];
    for (NSUInteger i = 0; i < _bars.count; i++) {
        CALayer *bar = _bars[i];
        CAKeyframeAnimation *anim = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
        anim.values = values[i];
        anim.keyTimes = @[@0, @0.36, @0.72, @1];
        anim.duration = durations[i];
        anim.repeatCount = HUGE_VALF;
        anim.calculationMode = kCAAnimationLinear;
        anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        anim.removedOnCompletion = NO;
        [bar addAnimation:anim forKey:kEqAnimKey];
    }
    _animating = YES;
}

@end

#pragma mark - playing track snapshot & watcher

static NSString *normalizeText(NSString *text) {
    if (![text isKindOfClass:NSString.class] || !text.length) return nil;
    NSString *cleaned = [text stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];
    cleaned = [cleaned stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return cleaned.length ? cleaned : nil;
}

static NSString *trackIDFromURI(NSString *uri) {
    if (![uri hasPrefix:kTrackURIPrefix] || uri.length <= kTrackURIPrefix.length) return nil;
    NSString *rest = [uri substringFromIndex:kTrackURIPrefix.length];
    return [rest rangeOfString:@":"].location == NSNotFound ? rest : nil;
}

static BOOL looksNumericPlayCount(NSString *text) {
    if (!text.length) return NO;
    BOOL sawDigit = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (ch >= '0' && ch <= '9') {
            sawDigit = YES;
        } else if (ch == ',' || ch == '.' || ch == ' ' || ch == 0x00A0 || ch == 0x202F) {
            continue;
        } else {
            return NO;
        }
    }
    return sawDigit;
}

static BOOL subtitleMatchesArtist(NSString *candidate, NSString *target) {
    if (!candidate.length || !target.length) return NO;
    NSComparisonResult cmp = [candidate compare:target options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch];
    if (cmp == NSOrderedSame) return YES;
    NSRange found = [candidate rangeOfString:target options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch];
    if (found.location == 0 && found.length < candidate.length) {
        unichar next = [candidate characterAtIndex:found.length];
        if (next == ',' || next == 0x2022 || next == 0x00B7) return YES;
        if (next == ' ' && found.length + 1 < candidate.length) {
            unichar after = [candidate characterAtIndex:found.length + 1];
            if (after == 0x2022 || after == 0x00B7 || after == '-') return YES;
        }
    }
    // Check comma/bullet-separated segments (e.g. "Artist A, Artist B" or "1,234 • Artist A").
    NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@",\u2022\u00B7"];
    NSArray<NSString *> *parts = [candidate componentsSeparatedByCharactersInSet:seps];
    for (NSString *part in parts) {
        NSString *trimmed = normalizeText(part);
        if (trimmed && [trimmed compare:target options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch] == NSOrderedSame) return YES;
    }
    return NO;
}

static NSString *sg_playingTrackID;
static NSString *sg_playingTitle;
static NSString *sg_playingArtist;
static NSSet<NSString *> *sg_playingAllArtists;
static NSString *sg_playingContextURI;
static BOOL sg_playingPaused;

static NSMapTable<UIView *, void (^)(UIView *)> *sg_watchedPages;
static atomic_bool sg_seenAppleMusic;
static atomic_bool sg_seenRowTint;

static void updateSnapshotFromState(SPTPlayerState *state) {
    SPTPlayerTrack *track = state.track;
    NSString *uri = SGURIString(track.URI);
    sg_playingTrackID = trackIDFromURI(uri);
    sg_playingTitle = normalizeText(track.trackTitle);
    sg_playingArtist = normalizeText(track.artistName);
    NSMutableSet<NSString *> *artists = [NSMutableSet set];
    if (sg_playingArtist) [artists addObject:sg_playingArtist];
    NSDictionary *meta = track.metadata;
    if ([meta isKindOfClass:NSDictionary.class]) {
        NSString *first = normalizeText(meta[@"artist_name"]);
        if (first) [artists addObject:first];
        for (int i = 1; i <= 8; i++) {
            NSString *key = [NSString stringWithFormat:@"artist_name:%d", i];
            NSString *name = normalizeText(meta[key]);
            if (!name) break;
            [artists addObject:name];
        }
    }
    sg_playingAllArtists = artists.count ? [artists copy] : nil;
    sg_playingContextURI = SGURIString(state.contextURI);
    sg_playingPaused = state.isPaused;
}

static void relayoutAllPages(void) {
    if (!sg_watchedPages) return;
    NSArray<UIView *> *pages = sg_watchedPages.keyEnumerator.allObjects;
    for (UIView *page in pages) {
        void (^relayout)(UIView *) = [sg_watchedPages objectForKey:page];
        if (relayout) relayout(page);
    }
}

static void updateAllEqualizers(void) {
    for (SGREqualizerView *eq in sg_activeEqualizers.allObjects) {
        eq.paused = sg_playingPaused;
        [eq updateAnimation];
    }
}

@interface SGRPlayingRowWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRPlayingRowWatcher
- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSString *prevID = sg_playingTrackID;
    NSString *prevTitle = sg_playingTitle;
    NSString *prevArtist = sg_playingArtist;
    NSString *prevCtx = sg_playingContextURI;
    BOOL prevPaused = sg_playingPaused;

    updateSnapshotFromState(state);

    BOOL trackChanged = (prevID != sg_playingTrackID && ![prevID isEqualToString:sg_playingTrackID]) ||
                        (prevTitle != sg_playingTitle && ![prevTitle isEqualToString:sg_playingTitle]) ||
                        (prevArtist != sg_playingArtist && ![prevArtist isEqualToString:sg_playingArtist]) ||
                        (prevCtx != sg_playingContextURI && ![prevCtx isEqualToString:sg_playingContextURI]);
    if (trackChanged) relayoutAllPages();
    if (prevPaused != sg_playingPaused || trackChanged) updateAllEqualizers();
}
@end

static void ensureWatcher(void) {
    static SGRPlayingRowWatcher *watcher;
    if (watcher) return;
    watcher = [SGRPlayingRowWatcher new];
    sg_watchedPages = [NSMapTable weakToStrongObjectsMapTable];
    sg_inBackground = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
    updateSnapshotFromState(SGPlayerState());
    SGAddPlayerStateObserver(watcher);

    atomic_store(&sg_seenAppleMusic, SGFlag(SGRKeyPlayingRowAppleMusic, NO));
    atomic_store(&sg_seenRowTint, SGFlag(SGRKeyPlayingRowTint, NO));
    SGObservePrefs(^{
        bool nowAM = SGFlag(SGRKeyPlayingRowAppleMusic, NO);
        bool nowTint = SGFlag(SGRKeyPlayingRowTint, NO);
        bool changedAM = atomic_exchange(&sg_seenAppleMusic, nowAM) != nowAM;
        bool changedTint = atomic_exchange(&sg_seenRowTint, nowTint) != nowTint;
        if (!changedAM && !changedTint) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            relayoutAllPages();
        });
    });

    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            sg_inBackground = YES;
            updateAllEqualizers();
        });
    }];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            sg_inBackground = NO;
            updateAllEqualizers();
        });
    }];
    [center addObserverForName:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            updateAllEqualizers();
        });
    }];
}

#pragma mark - public helpers & settings

BOOL SGRPlayingRowAppleMusicEnabled(void) {
    return SGFlag(SGRKeyPlayingRowAppleMusic, NO);
}

BOOL SGRPlayingRowTintEnabled(void) {
    return SGFlag(SGRKeyPlayingRowTint, NO);
}

SGModSection *SGRPlayingRowSection(void) {
    SGModRow *appleMusic = SGWithSymbol(SGAppliesAtOnce(SGOptionRow(
        @"Apple Music playing indicator",
        @"Shows the equalizer on covers in playlists and in place of the track number on albums",
        SGRKeyPlayingRowAppleMusic)), @"waveform");
    SGModRow *rowTint = SGWithSymbol(SGAppliesAtOnce(SGOptionRow(
        @"Highlight playing track row",
        @"A soft borderless tint behind the playing track",
        SGRKeyPlayingRowTint)), @"rectangle.fill");
    return SGSection(@"Playing track", @[appleMusic, rowTint]);
}

void SGRPlayingRowWatchPage(UIView *page, void (^relayout)(UIView *page)) {
    if (!page || !relayout) return;
    ensureWatcher();
    if ([sg_watchedPages objectForKey:page]) return;
    [sg_watchedPages setObject:[relayout copy] forKey:page];
}

NSString *SGRPlayingRowTrackIDFromRow(UIView *row) {
    if (!row) return nil;
    UIView *btn = SGRFindByIdentifier(row, @"Components.UI.ContextMenuButton*", &kMoreBtnKey);
    NSString *ident = btn.accessibilityIdentifier;
    if (!ident.length || ![ident hasPrefix:kMenuButtonPrefix]) return nil;
    NSString *tail = [ident substringFromIndex:kMenuButtonPrefix.length];
    return tail.length ? tail : nil;
}

BOOL SGRPlayingRowMatches(NSString *trackID, NSString *titleText, NSString *subtitleText, NSString *albumArtist) {
    ensureWatcher();
    if (!sg_playingTrackID && !sg_playingTitle) return NO;
    if (trackID.length && sg_playingTrackID.length) {
        return [trackID isEqualToString:sg_playingTrackID];
    }
    if (!sg_playingTitle) return NO;
    NSString *rowTitle = normalizeText(titleText);
    if (!rowTitle || [rowTitle compare:sg_playingTitle options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch] != NSOrderedSame) {
        return NO;
    }
    NSString *candidate = normalizeText(subtitleText);
    if (!candidate || looksNumericPlayCount(candidate)) candidate = normalizeText(albumArtist);
    if (!candidate) return NO;
    if (sg_playingArtist && subtitleMatchesArtist(candidate, sg_playingArtist)) return YES;
    for (NSString *artist in sg_playingAllArtists) {
        if (subtitleMatchesArtist(candidate, artist)) return YES;
    }
    return NO;
}

#pragma mark - per-row state, restore & apply

@interface SGRPlayingRowState : NSObject
@property (nonatomic, weak) UILabel *titleLabel;
@property (nonatomic, weak) UIView *titleView;
@property (nonatomic, weak) UIView *drawnBadge;
@property (nonatomic, weak) UIView *concealedIndicator;
@property (nonatomic, weak) UIView *hiddenNumber;
@property (nonatomic, strong) UIColor *origTitleColor;
@property (nonatomic, strong) UIColor *appliedTitleColor;
@property (nonatomic) BOOL didShiftTitle;
@property (nonatomic) CGAffineTransform origTitleTransform;
@property (nonatomic) CGAffineTransform appliedTitleTransform;
@property (nonatomic) BOOL didShiftBadge;
@property (nonatomic) CGAffineTransform origBadgeTransform;
@property (nonatomic) CGAffineTransform appliedBadgeTransform;
@property (nonatomic) BOOL didChangeTitleClips;
@property (nonatomic) BOOL origTitleClips;
@property (nonatomic) BOOL didHideNumber;
@property (nonatomic) CGFloat origNumberAlpha;
@property (nonatomic, strong) CALayer *tintLayer;
@property (nonatomic, strong) CALayer *leftBarLayer;
@property (nonatomic, strong) UIView *coverOverlay;
@property (nonatomic, strong) SGREqualizerView *coverEQ;
@property (nonatomic, strong) SGREqualizerView *slotEQ;
@end

@implementation SGRPlayingRowState
@end

BOOL SGRPlayingRowIndicatorConcealed(UIView *indicator) {
    return indicator && [objc_getAssociatedObject(indicator, &kConcealedFlagKey) boolValue];
}

static void concealIndicator(SGRPlayingRowState *st, UIView *indicator) {
    st.concealedIndicator = indicator;
    objc_setAssociatedObject(indicator, &kConcealedFlagKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SGRConceal(indicator);
}

static void applyHorizontalShift(SGRPlayingRowState *st, UILabel *titleLabel, UIView *drawnBadge, CGFloat dx) {
    if (titleLabel) {
        st.titleLabel = titleLabel;
        st.origTitleTransform = titleLabel.transform;
        st.appliedTitleTransform = CGAffineTransformTranslate(titleLabel.transform, dx, 0);
        st.didShiftTitle = YES;
        titleLabel.transform = st.appliedTitleTransform;
    }
    if (drawnBadge) {
        st.drawnBadge = drawnBadge;
        st.origBadgeTransform = drawnBadge.transform;
        st.appliedBadgeTransform = CGAffineTransformTranslate(drawnBadge.transform, dx, 0);
        st.didShiftBadge = YES;
        drawnBadge.transform = st.appliedBadgeTransform;
    }
}

static SGRPlayingRowState *stateOn(UIView *row, BOOL make) {
    SGRPlayingRowState *st = objc_getAssociatedObject(row, &kRowStateKey);
    if (!st && make) {
        st = [SGRPlayingRowState new];
        objc_setAssociatedObject(row, &kRowStateKey, st, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return st;
}

void SGRPlayingRowRestore(UIView *row) {
    if (!row) return;
    SGRPlayingRowState *st = stateOn(row, NO);
    if (!st) return;

    UILabel *titleLabel = st.titleLabel;
    if (titleLabel && st.appliedTitleColor && [titleLabel.textColor isEqual:st.appliedTitleColor]) {
        titleLabel.textColor = st.origTitleColor;
    }
    st.origTitleColor = nil;
    st.appliedTitleColor = nil;

    if (st.didShiftTitle && titleLabel && CGAffineTransformEqualToTransform(titleLabel.transform, st.appliedTitleTransform)) {
        titleLabel.transform = st.origTitleTransform;
    }
    st.didShiftTitle = NO;
    UIView *badge = st.drawnBadge;
    if (st.didShiftBadge && badge && CGAffineTransformEqualToTransform(badge.transform, st.appliedBadgeTransform)) {
        badge.transform = st.origBadgeTransform;
    }
    st.didShiftBadge = NO;
    st.titleLabel = nil;
    st.drawnBadge = nil;

    UIView *titleView = st.titleView;
    if (titleView && st.didChangeTitleClips) {
        titleView.clipsToBounds = st.origTitleClips;
    }
    st.didChangeTitleClips = NO;
    st.titleView = nil;

    UIView *concealed = st.concealedIndicator;
    if (concealed) {
        objc_setAssociatedObject(concealed, &kConcealedFlagKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SGRReveal(concealed);
    }
    st.concealedIndicator = nil;

    UIView *num = st.hiddenNumber;
    if (num && st.didHideNumber) num.alpha = st.origNumberAlpha;
    st.didHideNumber = NO;
    st.hiddenNumber = nil;

    if (st.tintLayer) st.tintLayer.hidden = YES;
    if (st.leftBarLayer) st.leftBarLayer.hidden = YES;
    if (st.coverOverlay) st.coverOverlay.hidden = YES;
    if (st.slotEQ) {
        st.slotEQ.hidden = YES;
        [st.slotEQ updateAnimation];
    }
    if (st.coverEQ) {
        st.coverEQ.hidden = YES;
        [st.coverEQ updateAnimation];
    }
}

static void showLeftBar(UIView *row, SGRPlayingRowState *st, UIColor *tint, BOOL isPlaylistStyle, BOOL rtl) {
    CALayer *bar = st.leftBarLayer;
    if (!bar) {
        bar = [CALayer layer];
        bar.zPosition = 2;
        bar.cornerRadius = 1.25;
        st.leftBarLayer = bar;
    }
    if (bar.superlayer != row.layer) [row.layer addSublayer:bar];
    CGSize size = row.bounds.size;
    CGFloat barH = isPlaylistStyle ? MIN(44.0, MAX(24.0, size.height - 12.0)) : MAX(24.0, size.height - 16.0);
    CGRect frame = CGRectMake(rtl ? size.width - 8.0 : 5.5, (size.height - barH) * 0.5, 2.5, barH);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    bar.backgroundColor = [tint colorWithAlphaComponent:0.92].CGColor;
    if (!CGRectEqualToRect(bar.frame, frame)) bar.frame = frame;
    bar.hidden = NO;
    [CATransaction commit];
}

static void showRowTint(UIView *row, SGRPlayingRowState *st, UIColor *tint, BOOL isPlaylistStyle) {
    CALayer *layer = st.tintLayer;
    if (!layer) {
        layer = [CALayer layer];
        layer.cornerCurve = kCACornerCurveContinuous;
        layer.borderWidth = 0;
        st.tintLayer = layer;
    }
    if (layer.superlayer != row.layer) [row.layer insertSublayer:layer atIndex:0];
    CGSize size = row.bounds.size;
    CGRect frame = CGRectMake(10.0, 2.5, MAX(0, size.width - 20.0), MAX(0, size.height - 5.0));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.cornerRadius = isPlaylistStyle ? 11.5 : 12.0;
    layer.backgroundColor = [tint colorWithAlphaComponent:0.10].CGColor;
    if (!CGRectEqualToRect(layer.frame, frame)) layer.frame = frame;
    layer.hidden = NO;
    [CATransaction commit];
}

static void showInlineEqualizer(UIView *row, SGRPlayingRowState *st, UIView *titleView, UILabel *titleLabel, UIView *drawnBadge, UIColor *tint, BOOL rtl) {
    CGRect titleInRow = [titleLabel.superview convertRect:titleLabel.frame toView:row];
    if (CGRectIsEmpty(titleInRow)) return;

    const CGFloat eqW = 12.0, eqH = 11.0, gap = 4.0, shift = eqW + gap;
    CGFloat dx = rtl ? -shift : shift;
    applyHorizontalShift(st, titleLabel, drawnBadge, dx);
    if (titleView && !titleView.clipsToBounds) {
        st.titleView = titleView;
        st.origTitleClips = titleView.clipsToBounds;
        st.didChangeTitleClips = YES;
        titleView.clipsToBounds = YES;
    }

    SGREqualizerView *eq = st.slotEQ;
    if (!eq) {
        eq = [[SGREqualizerView alloc] initWithFrame:CGRectZero];
        st.slotEQ = eq;
    }
    eq.barWidth = 2.4;
    eq.barGap = 1.8;
    eq.barColor = tint;
    eq.paused = sg_playingPaused;
    CGFloat x = rtl ? CGRectGetMaxX(titleInRow) - eqW : CGRectGetMinX(titleInRow);
    CGRect eqFrame = CGRectMake(x, CGRectGetMidY(titleInRow) - eqH * 0.5, eqW, eqH);
    if (!CGRectEqualToRect(eq.frame, eqFrame)) eq.frame = eqFrame;
    if (eq.superview != row) [row addSubview:eq];
    eq.hidden = NO;
    [eq updateAnimation];
}

static void shiftTitleOverConcealedIndicator(SGRPlayingRowState *st, UILabel *titleLabel, UIView *nativeIndicator, UIView *drawnBadge, UIView *row, BOOL rtl) {
    if (!titleLabel || !nativeIndicator) return;
    CGRect indInRow = [nativeIndicator.superview convertRect:nativeIndicator.frame toView:row];
    CGRect titleInRow = [titleLabel.superview convertRect:titleLabel.frame toView:row];
    if (CGRectIsEmpty(indInRow) || CGRectIsEmpty(titleInRow)) return;

    CGFloat indent = rtl ? (CGRectGetMaxX(indInRow) - CGRectGetMaxX(titleInRow))
                         : (CGRectGetMinX(titleInRow) - CGRectGetMinX(indInRow));
    if (indent < 1.0 || indent > 28.0) return;
    CGFloat dx = rtl ? indent : -indent;
    applyHorizontalShift(st, titleLabel, drawnBadge, dx);
}

BOOL SGRPlayingRowApply(UIView *row,
                        UIView *titleView,
                        UILabel *titleLabel,
                        UIView *nativeIndicator,
                        UIView *trackNumberView,
                        UIView *coverView,
                        UIView *drawnBadge,
                        UIColor *field,
                        NSString *trackID,
                        NSString *subtitleText,
                        NSString *albumArtist,
                        BOOL isPlaylistStyle) {
    if (!row || CGRectIsEmpty(row.bounds)) return NO;

    BOOL nativePlaying = nativeIndicator && !nativeIndicator.hidden && nativeIndicator.alpha > 0.01 && !CGRectIsEmpty(nativeIndicator.bounds);
    BOOL matches = SGRPlayingRowMatches(trackID, titleLabel.text, subtitleText, albumArtist);
    BOOL outOfContext = !nativePlaying && matches;
    if (!nativePlaying && !outOfContext) return NO;

    SGRPlayingRowState *st = stateOn(row, YES);
    UIColor *tint = SGRPlayingTintColor(field);
    BOOL rtl = SGRRightToLeft(row);
    BOOL appleMusic = SGRPlayingRowAppleMusicEnabled();
    BOOL rowTint = SGRPlayingRowTintEnabled();

    // 1) Vertical leading accent bar strictly for out-of-context playback (in both indicator modes).
    if (outOfContext) showLeftBar(row, st, tint, isPlaylistStyle, rtl);

    // 2) Tint the title label when Spotify didn't already mark the row as playing.
    if (outOfContext && titleLabel) {
        st.titleLabel = titleLabel;
        st.origTitleColor = titleLabel.textColor;
        st.appliedTitleColor = tint;
        titleLabel.textColor = tint;
    }

    // 3) Equalizer placement: Spotify default vs. Apple Music opt-in.
    if (!appleMusic) {
        if (outOfContext && titleLabel) {
            showInlineEqualizer(row, st, titleView, titleLabel, drawnBadge, tint, rtl);
        }
    } else {
        if (isPlaylistStyle && coverView) {
            CGRect coverFrame = [row convertRect:coverView.bounds fromView:coverView];
            if (!CGRectIsEmpty(coverFrame)) {
                UIView *overlay = st.coverOverlay;
                if (!overlay) {
                    overlay = [[UIView alloc] initWithFrame:coverFrame];
                    overlay.backgroundColor = [UIColor colorWithWhite:0 alpha:0.48];
                    overlay.layer.cornerRadius = SGRRadiusThumb;
                    overlay.layer.cornerCurve = kCACornerCurveContinuous;
                    overlay.clipsToBounds = YES;
                    overlay.userInteractionEnabled = NO;
                    overlay.isAccessibilityElement = NO;
                    SGREqualizerView *eq = [[SGREqualizerView alloc] initWithFrame:CGRectMake(0, 0, 14.0, 15.0)];
                    eq.barWidth = 2.8;
                    eq.barGap = 2.2;
                    eq.barColor = UIColor.whiteColor;
                    [overlay addSubview:eq];
                    st.coverOverlay = overlay;
                    st.coverEQ = eq;
                }
                if (!CGRectEqualToRect(overlay.frame, coverFrame)) overlay.frame = coverFrame;
                st.coverEQ.center = CGPointMake(coverFrame.size.width * 0.5, coverFrame.size.height * 0.5);
                st.coverEQ.paused = sg_playingPaused;
                if (overlay.superview != row) [row addSubview:overlay];
                overlay.hidden = NO;
                st.coverEQ.hidden = NO;
                [st.coverEQ updateAnimation];
                if (nativePlaying) {
                    concealIndicator(st, nativeIndicator);
                    shiftTitleOverConcealedIndicator(st, titleLabel, nativeIndicator, drawnBadge, row, rtl);
                }
            }
        } else if (!isPlaylistStyle && trackNumberView && trackNumberView.superview == row && !CGRectIsEmpty(trackNumberView.frame)) {
            st.hiddenNumber = trackNumberView;
            st.origNumberAlpha = trackNumberView.alpha;
            st.didHideNumber = YES;
            trackNumberView.alpha = 0;

            SGREqualizerView *eq = st.slotEQ;
            if (!eq) {
                eq = [[SGREqualizerView alloc] initWithFrame:CGRectZero];
                st.slotEQ = eq;
            }
            eq.barWidth = 2.6;
            eq.barGap = 2.0;
            eq.barColor = tint;
            eq.paused = sg_playingPaused;
            const CGFloat eqW = 12.0, eqH = 13.0;
            CGRect nf = trackNumberView.frame;
            CGFloat x = rtl ? CGRectGetMinX(nf) : CGRectGetMaxX(nf) - eqW;
            CGRect eqFrame = CGRectMake(x, CGRectGetMidY(nf) - eqH * 0.5, eqW, eqH);
            if (!CGRectEqualToRect(eq.frame, eqFrame)) eq.frame = eqFrame;
            if (eq.superview != row) [row addSubview:eq];
            eq.hidden = NO;
            [eq updateAnimation];
            if (nativePlaying) {
                concealIndicator(st, nativeIndicator);
                shiftTitleOverConcealedIndicator(st, titleLabel, nativeIndicator, drawnBadge, row, rtl);
            }
        } else if (outOfContext && titleLabel) {
            showInlineEqualizer(row, st, titleView, titleLabel, drawnBadge, tint, rtl);
        }
    }

    // 4) Optional soft borderless row tint.
    if (rowTint) {
        showRowTint(row, st, tint, isPlaylistStyle);
        return YES;
    }
    return NO;
}
