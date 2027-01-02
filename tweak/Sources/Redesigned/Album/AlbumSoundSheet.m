// Album sound and genre insights sheet for the redesigned Album page.
// Implements the full end-to-end flow:
//   Step 2: 1:1 loading skeleton (M1 + O2 geometry, zero layout jump)
//   Step 3: Overview collapsed (M1 1-row monochrome mosaic + compact BPM/key/vocal + 4C track counts)
//   Step 4: Overview expanded (all genres up to 8 + Collapse + same lower rows)
//   Step 5: Track list (T3-D: lead genre badge right, secondary tags · +N, quiet telemetry)
//   Step 6: Track detail (D2: track header + Play, track mini-mosaic matching M1, "Compared to album")
//
// Presented as a standard floating translucent Liquid Glass UISheetPresentationController (grabber-only on
// overview, grabber + circular Back button on drill-down; no close button, no title bar).
#import "Core/SGAsked.h"
#import "Core/SGCore.h"
#import "Core/SGGlass.h"
#import "Core/SGLanguage.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Player/SGPlace.h"
#import "Shared/SpotifyMetadata/SGAlbumSound.h"
#import "Album.h"

static char kSoundAskKey, kGlassKey;
static NSString *const kSoundDetentID = @"vitrine.albumSound.fit";

typedef NS_ENUM(NSInteger, SGRSoundStep) {
    SGRSoundStepOverview,
    SGRSoundStepTracks,
    SGRSoundStepTrackDetail,
};

// Warm champagne fallback for neutral/black/monochrome covers; otherwise derives a calm, luminous,
// single-color accent from the album cover's own field hue.
UIColor *SGRAlbumSoundAccent(UIColor *fieldColor) {
    UIColor *fallback = [UIColor colorWithRed:232.0 / 255.0 green:204.0 / 255.0 blue:158.0 / 255.0 alpha:1.0];
    if (!fieldColor) return fallback;
    CGFloat h = 0, s = 0, b = 0, a = 0;
    if (![fieldColor getHue:&h saturation:&s brightness:&b alpha:&a]) return fallback;
    if (s < 0.08 || b < 0.03) return fallback;
    CGFloat clampedSat = MIN(0.40, MAX(0.24, s * 0.72));
    return [UIColor colorWithHue:h saturation:clampedSat brightness:0.91 alpha:1.0];
}

static UIColor *monoFill(UIColor *accent, CGFloat strength) {
    return [accent colorWithAlphaComponent:0.08 + 0.24 * strength];
}

static UIColor *monoBorder(UIColor *accent, CGFloat strength) {
    return [accent colorWithAlphaComponent:0.14 + 0.34 * strength];
}

static UIColor *monoText(UIColor *accent, CGFloat strength) {
    return [accent colorWithAlphaComponent:0.68 + 0.32 * strength];
}

static UIColor *cardFill(void) {
    return [UIColor colorWithWhite:0.06 alpha:0.52];
}

static UIColor *secondaryInk(void) {
    return [UIColor colorWithWhite:1.0 alpha:SGRIncreaseContrast() ? 0.90 : 0.76];
}

static UIColor *mutedInk(void) {
    return [UIColor colorWithWhite:1.0 alpha:SGRIncreaseContrast() ? 0.74 : 0.56];
}

static UIFont *soundFont(CGFloat size, UIFontWeight weight, BOOL mono) {
    UIFont *base = [UIFont systemFontOfSize:size weight:weight];
    return mono ? SGRMonospacedDigitsFont(base) : base;
}

static CGRect rtlRect(BOOL rtl, CGFloat containerW, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    return CGRectMake(rtl ? containerW - x - w : x, y, w, h);
}

static UILabel *makeLabel(CGFloat size, UIFontWeight weight, BOOL mono, UIColor *color, NSTextAlignment align) {
    UILabel *label = [UILabel new];
    label.font = soundFont(size, weight, mono);
    label.textColor = color;
    label.textAlignment = align;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.userInteractionEnabled = NO;
    return label;
}

static UIImageView *makeSymbolView(NSString *name, CGFloat pt, UIFontWeight weight, UIColor *tint) {
    UIImageSymbolWeight sw = weight >= UIFontWeightBold ? UIImageSymbolWeightBold
                           : weight >= UIFontWeightSemibold ? UIImageSymbolWeightSemibold
                           : UIImageSymbolWeightMedium;
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:pt weight:sw];
    UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:name withConfiguration:cfg]];
    iv.tintColor = tint;
    iv.contentMode = UIViewContentModeCenter;
    iv.userInteractionEnabled = NO;
    return iv;
}

// Pressable rounded card control with subtle spring bounce feedback.
@interface SGRSoundControl : UIControl
@property (nonatomic, copy) void (^onTap)(void);
@end

@implementation SGRSoundControl
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    [self addTarget:self action:@selector(sgr_down) forControlEvents:UIControlEventTouchDown];
    [self addTarget:self action:@selector(sgr_up) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self addTarget:self action:@selector(sgr_tap) forControlEvents:UIControlEventTouchUpInside];
    return self;
}
- (void)sgr_down {
    SGRAnimate(SGRMotionPress, ^{ self.transform = CGAffineTransformMakeScale(0.97, 0.97); }, nil);
}
- (void)sgr_up {
    SGRAnimate(SGRMotionPress, ^{ self.transform = CGAffineTransformIdentity; }, nil);
}
- (void)sgr_tap {
    if (self.onTap) self.onTap();
}
@end

// Soft diagonal shimmer placeholder block used in Step 2 (Loading Skeleton).
@interface SGRSoundShimmerBox : UIView
@property (nonatomic, strong) UIColor *accent;
@end

@implementation SGRSoundShimmerBox {
    CAGradientLayer *_shimmer;
}
- (instancetype)initWithAccent:(UIColor *)accent radius:(CGFloat)radius base:(UIColor *)base {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    _accent = accent;
    self.backgroundColor = base;
    self.layer.cornerRadius = radius;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.11].CGColor;
    self.layer.borderWidth = 0.8;
    self.clipsToBounds = YES;
    _shimmer = [CAGradientLayer layer];
    _shimmer.colors = @[
        (id)[UIColor colorWithWhite:1 alpha:0].CGColor,
        (id)[accent colorWithAlphaComponent:0.14].CGColor,
        (id)[UIColor colorWithWhite:1 alpha:0].CGColor,
    ];
    _shimmer.startPoint = CGPointMake(0, 0.2);
    _shimmer.endPoint = CGPointMake(1, 0.8);
    _shimmer.locations = @[@(-0.4), @(-0.1), @(0.2)];
    [self.layer addSublayer:_shimmer];
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _shimmer.frame = self.bounds;
    if (!SGRReduceMotion() && ![_shimmer animationForKey:@"shimmer"]) {
        CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"locations"];
        anim.fromValue = @[@(-0.6), @(-0.25), @(0.1)];
        anim.toValue = @[@(0.9), @(1.25), @(1.6)];
        anim.duration = 1.35;
        anim.repeatCount = HUGE_VALF;
        anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_shimmer addAnimation:anim forKey:@"shimmer"];
    }
}
@end

// MARK: - Main Sheet Controller

@interface SGRAlbumSoundSheet : UIViewController
- (instancetype)initWithAlbumURI:(NSString *)albumURI accent:(UIColor *)accent;
- (CGFloat)preferredSheetHeightForMax:(CGFloat)maxHeight;
@end

@implementation SGRAlbumSoundSheet {
    NSString *_albumURI;
    UIColor *_accent;
    SGRSoundStep _step;
    BOOL _loading;
    BOOL _failed;
    BOOL _mosaicExpanded;
    NSUInteger _retryAttempt;
    SGAlbumSound *_sound;
    NSString *_genreFilter;
    SGAlbumTrackSound *_selectedTrack;

    UIView *_contentHost;
    SGRSoundControl *_backButton;
    UIScrollView *_scroll;
    UIView *_scrollBody;
}

- (instancetype)initWithAlbumURI:(NSString *)albumURI accent:(UIColor *)accent {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _albumURI = [albumURI copy];
    _accent = accent ?: SGRAlbumSoundAccent(nil);
    _step = SGRSoundStepOverview;
    _sound = SGAlbumSoundCached(_albumURI);
    _loading = (_sound == nil);
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    if (SGBelowiOS26()) SGRGlassPaneIn(self.view, &kGlassKey, SGRSheetCornerRadius());

    _contentHost = [UIView new];
    _contentHost.backgroundColor = UIColor.clearColor;
    [self.view addSubview:_contentHost];

    _scroll = [UIScrollView new];
    _scroll.backgroundColor = UIColor.clearColor;
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.alwaysBounceVertical = NO;
    [_contentHost addSubview:_scroll];

    _scrollBody = [UIView new];
    _scrollBody.backgroundColor = UIColor.clearColor;
    [_scroll addSubview:_scrollBody];

    _backButton = [[SGRSoundControl alloc] initWithFrame:CGRectZero];
    _backButton.backgroundColor = [UIColor colorWithWhite:1 alpha:0.13];
    _backButton.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.24].CGColor;
    _backButton.layer.borderWidth = 0.8;
    _backButton.accessibilityLabel = SGL(@"Back");
    _backButton.hidden = YES;
    __weak SGRAlbumSoundSheet *weakSelf = self;
    _backButton.onTap = ^{
        SGRAlbumSoundSheet *strong = weakSelf;
        if (strong) [strong sgr_goBack];
    };
    [_contentHost addSubview:_backButton];

    [self sgr_rebuildContentAnimated:NO];
    if (_loading) [self sgr_loadSound];
}

- (void)sgr_loadSound {
    _loading = YES;
    _failed = NO;
    __weak SGRAlbumSoundSheet *weakSelf = self;
    NSArray *question = @[_albumURI, @(_retryAttempt)];
    SGAsk(self, &kSoundAskKey, question, ^(void (^answer)(id, BOOL)) {
        SGAlbumSoundFetch(self->_albumURI, ^(SGAlbumSound *sound, BOOL answered) {
            answer(sound, answered);
        });
    }, ^(SGAsked<SGAlbumSound *> *asked) {
        SGRAlbumSoundSheet *strong = weakSelf;
        if (!strong) return;
        strong->_loading = NO;
        if (asked.state == SGAskedFailed) {
            strong->_failed = YES;
            strong->_sound = nil;
        } else {
            strong->_failed = NO;
            strong->_sound = asked.value;
        }
        [strong sgr_rebuildContentAnimated:YES];
    });
}

- (void)sgr_goBack {
    if (_step == SGRSoundStepTrackDetail) {
        _step = SGRSoundStepTracks;
        _selectedTrack = nil;
    } else {
        _step = SGRSoundStepOverview;
        _genreFilter = nil;
    }
    [self sgr_rebuildContentAnimated:YES];
}

- (BOOL)sgr_isRTL {
    return self.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
}

- (void)sgr_updateBackGlyph {
    for (UIView *sub in _backButton.subviews) [sub removeFromSuperview];
    UIImageView *chev = makeSymbolView([self sgr_isRTL] ? @"chevron.right" : @"chevron.left", 12, UIFontWeightSemibold, [UIColor colorWithWhite:1 alpha:0.94]);
    chev.frame = _backButton.bounds;
    chev.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_backButton addSubview:chev];
}

- (NSArray<SGAlbumTrackSound *> *)sgr_displayedTracks {
    if (!_sound.tracks.count) return @[];
    if (!_genreFilter.length) return _sound.tracks;
    NSString *target = _genreFilter;
    return [_sound.tracks sortedArrayUsingComparator:^NSComparisonResult(SGAlbumTrackSound *a, SGAlbumTrackSound *b) {
        NSInteger pa = 0, pb = 0;
        for (SGAlbumTagWeight *t in a.tags) if ([t.name isEqualToString:target]) { pa = t.percent; break; }
        for (SGAlbumTagWeight *t in b.tags) if ([t.name isEqualToString:target]) { pb = t.percent; break; }
        if (pa != pb) return pa > pb ? NSOrderedAscending : NSOrderedDescending;
        return a.number < b.number ? NSOrderedAscending : NSOrderedDescending;
    }];
}

- (BOOL)sgr_hasAudioRow {
    return _sound && (_sound.minBPM > 0 || _sound.dominantKey.length > 0 || _sound.meanVocalPct >= 0);
}

- (CGFloat)sgr_mosaicHeight {
    if (_loading) return 68;
    NSUInteger n = _sound.genres.count;
    if (n == 0) return 0;
    if (!_mosaicExpanded || n <= 2) return 68;
    CGFloat h = 72; // row 1 (top 2)
    if (n > 2) h += 6 + 58; // row 2 (#3..#5)
    if (n > 5) h += 6 + 42; // row 3 (#6..#8)
    h += 6 + 32; // collapse pill
    return h;
}

- (CGFloat)sgr_detailContentHeight {
    SGAlbumTrackSound *tr = _selectedTrack;
    if (!tr) return 320;
    CGFloat h = 44; // track title + "04 of 6" + Play
    NSUInteger tagCount = MIN(tr.tags.count, (NSUInteger)6);
    if (tagCount > 0) {
        h += 10 + 62;
        if (tagCount > 2) h += 7 + 50;
        if (tagCount > 4) h += 7 + 40;
    }
    BOOL hasTempo = tr.bpm > 0;
    BOOL hasVocal = tr.vocalPct >= 0;
    BOOL hasKey = tr.key.length > 0;
    if (hasTempo || hasVocal || hasKey) {
        h += 10 + 36; // gap + card top + "Compared to album"
        if (hasTempo) h += (_sound.maxBPM > _sound.minBPM ? 58 : 30);
        if (hasVocal) h += (_sound.maxVocalPct > _sound.minVocalPct ? 58 : 30);
        if (hasKey) h += 28;
        h += 8;
    }
    return h;
}

- (CGFloat)sgr_trackCardHeight {
    return _sound.leadBuckets.count > 0 ? 104 : 42;
}

- (CGFloat)preferredSheetHeightForMax:(CGFloat)maxHeight {
    // UIKit's custom detent height excludes bottom safe-area inset (UIKit adds it automatically).
    CGFloat bottomPad = 16;
    CGFloat wanted = 280;

    if (_step == SGRSoundStepOverview) {
        if (_loading) {
            wanted = 26 + 68 + 9 + 48 + 9 + 104 + bottomPad;
        } else if (_failed || (!_sound.genres.count && ![self sgr_hasAudioRow])) {
            wanted = 26 + (_failed ? 114 : 76) + bottomPad;
        } else {
            CGFloat y = 26;
            CGFloat mh = [self sgr_mosaicHeight];
            if (mh > 0) y += mh + 9;
            if ([self sgr_hasAudioRow]) y += 48 + 9;
            if (_sound.tracks.count > 0) y += [self sgr_trackCardHeight];
            else if (y > 26) y -= 9;
            wanted = y + bottomPad;
        }
    } else if (_step == SGRSoundStepTracks) {
        NSUInteger count = _sound.tracks.count;
        CGFloat listH = count > 0 ? (CGFloat)count * 88 + (CGFloat)(count - 1) * 8 : 100;
        wanted = 56 + listH + bottomPad;
    } else {
        wanted = 56 + [self sgr_detailContentHeight] + bottomPad;
    }
    return MIN(maxHeight, MAX(140, wanted));
}

- (void)sgr_rebuildContentAnimated:(BOOL)animated {
    _backButton.hidden = (_step == SGRSoundStepOverview);
    if (!_backButton.hidden) [self sgr_updateBackGlyph];

    void (^swap)(void) = ^{
        for (UIView *sub in self->_scrollBody.subviews) [sub removeFromSuperview];
        if (self->_step == SGRSoundStepOverview) {
            if (self->_loading) [self sgr_buildSkeleton];
            else if (self->_failed || (!self->_sound.genres.count && ![self sgr_hasAudioRow])) [self sgr_buildStatusState];
            else [self sgr_buildOverview];
        } else if (self->_step == SGRSoundStepTracks) {
            [self sgr_buildTracksList];
        } else {
            [self sgr_buildTrackDetail];
        }
        self->_scroll.contentOffset = CGPointZero;
        [self.view setNeedsLayout];
        [self.view layoutIfNeeded];
    };

    if (animated && self.view.window) {
        [UIView transitionWithView:_scroll duration:0.22 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction animations:swap completion:nil];
        UISheetPresentationController *sheet = self.sheetPresentationController;
        if (sheet) {
            [sheet animateChanges:^{
                [sheet invalidateDetents];
            }];
        }
    } else {
        swap();
    }
}

#pragma mark - Step 2: Loading Skeleton (1:1 M1 + O2 geometry)

- (void)sgr_buildSkeleton {
    // Tags: 101..103 mosaic row, 104 audio row, 105 track card (laid out in layoutSubviews).
    SGRSoundShimmerBox *b1 = [[SGRSoundShimmerBox alloc] initWithAccent:_accent radius:15 base:[_accent colorWithAlphaComponent:0.11]];
    b1.tag = 101;
    [_scrollBody addSubview:b1];
    UIView *l1a = [UIView new]; l1a.backgroundColor = [UIColor colorWithWhite:1 alpha:0.14]; l1a.layer.cornerRadius = 6; l1a.tag = 1; [b1 addSubview:l1a];
    UIView *l1b = [UIView new]; l1b.backgroundColor = [_accent colorWithAlphaComponent:0.24]; l1b.layer.cornerRadius = 5; l1b.tag = 2; [b1 addSubview:l1b];

    SGRSoundShimmerBox *b2 = [[SGRSoundShimmerBox alloc] initWithAccent:_accent radius:15 base:[UIColor colorWithWhite:1 alpha:0.07]];
    b2.tag = 102;
    [_scrollBody addSubview:b2];
    UIView *l2a = [UIView new]; l2a.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; l2a.layer.cornerRadius = 5.5; l2a.tag = 1; [b2 addSubview:l2a];
    UIView *l2b = [UIView new]; l2b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10]; l2b.layer.cornerRadius = 5; l2b.tag = 2; [b2 addSubview:l2b];

    SGRSoundShimmerBox *b3 = [[SGRSoundShimmerBox alloc] initWithAccent:_accent radius:15 base:[UIColor colorWithWhite:1 alpha:0.06]];
    b3.tag = 103;
    [_scrollBody addSubview:b3];
    UIView *l3a = [UIView new]; l3a.backgroundColor = [UIColor colorWithWhite:1 alpha:0.11]; l3a.layer.cornerRadius = 5; l3a.tag = 1; [b3 addSubview:l3a];

    SGRSoundShimmerBox *audio = [[SGRSoundShimmerBox alloc] initWithAccent:_accent radius:16 base:cardFill()];
    audio.tag = 104;
    [_scrollBody addSubview:audio];
    UIView *aa = [UIView new]; aa.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; aa.layer.cornerRadius = 6; aa.tag = 1; [audio addSubview:aa];
    UIView *ab = [UIView new]; ab.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10]; ab.layer.cornerRadius = 4.5; ab.tag = 2; [audio addSubview:ab];
    UIView *ac = [UIView new]; ac.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; ac.layer.cornerRadius = 2.5; ac.tag = 3; [audio addSubview:ac];

    SGRSoundShimmerBox *card = [[SGRSoundShimmerBox alloc] initWithAccent:_accent radius:20 base:cardFill()];
    card.tag = 105;
    [_scrollBody addSubview:card];
    UIView *ct = [UIView new]; ct.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12]; ct.layer.cornerRadius = 5; ct.tag = 1; [card addSubview:ct];
    SGRSoundShimmerBox *cL = [[SGRSoundShimmerBox alloc] initWithAccent:_accent radius:14 base:[_accent colorWithAlphaComponent:0.08]];
    cL.tag = 2; [card addSubview:cL];
    SGRSoundShimmerBox *cR = [[SGRSoundShimmerBox alloc] initWithAccent:_accent radius:14 base:[UIColor colorWithWhite:1 alpha:0.06]];
    cR.tag = 3; [card addSubview:cR];
}

- (void)sgr_buildStatusState {
    UIView *box = [UIView new];
    box.tag = 900;
    box.backgroundColor = cardFill();
    box.layer.cornerRadius = 20;
    box.layer.cornerCurve = kCACornerCurveContinuous;
    [_scrollBody addSubview:box];

    UILabel *msg = makeLabel(14.5, UIFontWeightSemibold, NO, secondaryInk(), NSTextAlignmentCenter);
    msg.numberOfLines = 2;
    msg.text = _failed ? SGL(@"Could not load album sound") : SGL(@"No sound data for this album");
    msg.tag = 1;
    [box addSubview:msg];

    if (_failed) {
        SGRSoundControl *retry = [SGRSoundControl new];
        retry.backgroundColor = monoFill(_accent, 0.85);
        retry.layer.cornerRadius = 14;
        retry.layer.borderColor = monoBorder(_accent, 0.85).CGColor;
        retry.layer.borderWidth = 0.8;
        retry.tag = 2;
        retry.accessibilityLabel = SGL(@"Try again");
        UILabel *rl = makeLabel(13.5, UIFontWeightSemibold, NO, [UIColor colorWithWhite:1 alpha:0.96], NSTextAlignmentCenter);
        rl.text = SGL(@"Try again");
        rl.tag = 1;
        [retry addSubview:rl];
        __weak SGRAlbumSoundSheet *weakSelf = self;
        retry.onTap = ^{
            SGRAlbumSoundSheet *strong = weakSelf;
            if (!strong) return;
            strong->_retryAttempt++;
            strong->_loading = YES;
            strong->_failed = NO;
            [strong sgr_rebuildContentAnimated:YES];
            [strong sgr_loadSound];
        };
        [box addSubview:retry];
    }
}

#pragma mark - Steps 3 & 4: Overview (M1 Collapsed / Expanded + O2 Audio + 4C Track Split)

- (SGRSoundControl *)sgr_makeMosaicTile:(SGAlbumTagWeight *)tag rank:(NSUInteger)rank titleSize:(CGFloat)size compact:(BOOL)compact {
    CGFloat strength = MAX(0.08, 1.0 - (CGFloat)rank * 0.13);
    SGRSoundControl *tile = [SGRSoundControl new];
    tile.backgroundColor = monoFill(_accent, strength);
    tile.layer.cornerRadius = 15;
    tile.layer.borderColor = monoBorder(_accent, strength).CGColor;
    tile.layer.borderWidth = 0.9;
    tile.accessibilityLabel = [NSString stringWithFormat:@"%@, %ld%%", tag.name, (long)tag.percent];

    UILabel *nameL = makeLabel(size, compact ? UIFontWeightSemibold : UIFontWeightBold, NO, [UIColor colorWithWhite:1 alpha:0.97], NSTextAlignmentNatural);
    nameL.text = compact ? tag.shortName : tag.name;
    nameL.tag = 1;
    [tile addSubview:nameL];

    UILabel *pctL = makeLabel(compact ? size - 0.5 : size - 2.0, UIFontWeightBold, YES, monoText(_accent, strength), compact ? NSTextAlignmentRight : NSTextAlignmentNatural);
    pctL.text = [NSString stringWithFormat:@"%ld%%", (long)tag.percent];
    pctL.tag = 2;
    [tile addSubview:pctL];

    NSString *filterName = tag.name;
    __weak SGRAlbumSoundSheet *weakSelf = self;
    tile.onTap = ^{
        SGRAlbumSoundSheet *strong = weakSelf;
        if (!strong || !strong->_sound.tracks.count) return;
        strong->_genreFilter = filterName;
        strong->_step = SGRSoundStepTracks;
        [strong sgr_rebuildContentAnimated:YES];
    };
    return tile;
}

- (void)sgr_buildOverview {
    NSArray<SGAlbumTagWeight *> *genres = _sound.genres;
    NSUInteger gCount = genres.count;
    __weak SGRAlbumSoundSheet *weakSelf = self;

    // Mosaic container (tag 200)
    if (gCount > 0) {
        UIView *mosaic = [UIView new];
        mosaic.tag = 200;
        [_scrollBody addSubview:mosaic];

        if (!_mosaicExpanded || gCount <= 2) {
            NSUInteger shown = MIN(gCount, (NSUInteger)2);
            for (NSUInteger i = 0; i < shown; i++) {
                SGRSoundControl *t = [self sgr_makeMosaicTile:genres[i] rank:i titleSize:(i == 0 ? 18 : 14.5) compact:NO];
                t.tag = (NSInteger)(10 + i);
                [mosaic addSubview:t];
            }
            if (gCount > 2) {
                NSUInteger extra = MIN(gCount, (NSUInteger)8) - 2;
                SGRSoundControl *exp = [SGRSoundControl new];
                exp.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
                exp.layer.cornerRadius = 15;
                exp.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
                exp.layer.borderWidth = 0.9;
                exp.tag = 20;
                exp.accessibilityLabel = SGL(@"Show all genres");
                UILabel *pl = makeLabel(15, UIFontWeightBold, YES, [UIColor colorWithWhite:1 alpha:0.92], NSTextAlignmentCenter);
                pl.text = [NSString stringWithFormat:@"+%lu", (unsigned long)extra];
                pl.tag = 1;
                [exp addSubview:pl];
                UIImageView *ch = makeSymbolView(@"chevron.down", 10, UIFontWeightBold, [UIColor colorWithWhite:1 alpha:0.56]);
                ch.tag = 2;
                [exp addSubview:ch];
                exp.onTap = ^{
                    SGRAlbumSoundSheet *strong = weakSelf;
                    if (!strong) return;
                    strong->_mosaicExpanded = YES;
                    [strong sgr_rebuildContentAnimated:YES];
                };
                [mosaic addSubview:exp];
            }
        } else {
            NSUInteger shown = MIN(gCount, (NSUInteger)8);
            for (NSUInteger i = 0; i < shown; i++) {
                BOOL compact = i >= 5;
                CGFloat fs = i == 0 ? 19 : (i == 1 ? 16 : (i < 5 ? 13.5 : 12));
                SGRSoundControl *t = [self sgr_makeMosaicTile:genres[i] rank:i titleSize:fs compact:compact];
                t.tag = (NSInteger)(10 + i);
                [mosaic addSubview:t];
            }
            SGRSoundControl *col = [SGRSoundControl new];
            col.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
            col.layer.cornerRadius = 12;
            col.tag = 21;
            col.accessibilityLabel = SGL(@"Show less");
            UILabel *cl = makeLabel(12, UIFontWeightSemibold, NO, secondaryInk(), NSTextAlignmentCenter);
            cl.text = SGL(@"Show less");
            cl.tag = 1;
            [col addSubview:cl];
            UIImageView *ch = makeSymbolView(@"chevron.up", 9.5, UIFontWeightBold, secondaryInk());
            ch.tag = 2;
            [col addSubview:ch];
            col.onTap = ^{
                SGRAlbumSoundSheet *strong = weakSelf;
                if (!strong) return;
                strong->_mosaicExpanded = NO;
                [strong sgr_rebuildContentAnimated:YES];
            };
            [mosaic addSubview:col];
        }
    }

    // Compact Audio Row (tag 201)
    if ([self sgr_hasAudioRow]) {
        UIView *ar = [UIView new];
        ar.tag = 201;
        ar.backgroundColor = cardFill();
        ar.layer.cornerRadius = 16;
        ar.layer.cornerCurve = kCACornerCurveContinuous;
        [_scrollBody addSubview:ar];

        NSMutableArray<NSString *> *leftParts = [NSMutableArray array];
        if (_sound.minBPM > 0) {
            if (_sound.maxBPM > _sound.minBPM) {
                [leftParts addObject:[NSString stringWithFormat:@"%ld–%ld BPM", (long)_sound.minBPM, (long)_sound.maxBPM]];
            } else {
                [leftParts addObject:[NSString stringWithFormat:SGL(@"%ld BPM"), (long)_sound.minBPM]];
            }
        }
        if (_sound.dominantKey.length) [leftParts addObject:_sound.dominantKey];
        UILabel *bpmL = makeLabel(13.5, UIFontWeightBold, YES, [UIColor colorWithWhite:1 alpha:0.95], NSTextAlignmentNatural);
        bpmL.text = [leftParts componentsJoinedByString:@" · "];
        bpmL.tag = 1;
        [ar addSubview:bpmL];

        if (_sound.meanVocalPct >= 0) {
            UILabel *vocL = makeLabel(11.5, UIFontWeightSemibold, YES, _accent, NSTextAlignmentRight);
            vocL.text = [NSString stringWithFormat:SGL(@"Vocals %ld%%"), (long)_sound.meanVocalPct];
            vocL.tag = 2;
            [ar addSubview:vocL];

            UIView *trough = [UIView new];
            trough.backgroundColor = [UIColor colorWithWhite:1 alpha:0.18];
            trough.layer.cornerRadius = 2.5;
            trough.tag = 3;
            [ar addSubview:trough];

            UIView *fill = [UIView new];
            fill.backgroundColor = _accent;
            fill.layer.cornerRadius = 2.5;
            fill.tag = 4;
            [ar addSubview:fill];
        }
    }

    // 4C Track Split Card by count (tag 202)
    if (_sound.tracks.count > 0) {
        SGRSoundControl *card = [SGRSoundControl new];
        card.tag = 202;
        card.backgroundColor = cardFill();
        card.layer.cornerRadius = 20;
        card.accessibilityLabel = SGL(@"By track");
        card.onTap = ^{
            SGRAlbumSoundSheet *strong = weakSelf;
            if (!strong) return;
            strong->_genreFilter = nil;
            strong->_step = SGRSoundStepTracks;
            [strong sgr_rebuildContentAnimated:YES];
        };
        [_scrollBody addSubview:card];

        UILabel *hdr = makeLabel(13, UIFontWeightSemibold, NO, secondaryInk(), NSTextAlignmentNatural);
        hdr.text = SGL(@"By track");
        hdr.tag = 1;
        [card addSubview:hdr];

        UIImageView *chev = makeSymbolView([self sgr_isRTL] ? @"chevron.left" : @"chevron.right", 10.5, UIFontWeightSemibold, [UIColor colorWithWhite:1 alpha:0.50]);
        chev.tag = 2;
        [card addSubview:chev];

        NSArray<SGAlbumLeadBucket *> *buckets = _sound.leadBuckets;
        NSUInteger shown = MIN(buckets.count, (NSUInteger)2);
        for (NSUInteger i = 0; i < shown; i++) {
            SGAlbumLeadBucket *b = buckets[i];
            BOOL primary = (i == 0);
            UIView *pill = [UIView new];
            pill.userInteractionEnabled = NO;
            pill.backgroundColor = primary ? monoFill(_accent, 0.90) : [UIColor colorWithWhite:1 alpha:0.08];
            pill.layer.cornerRadius = 14;
            pill.layer.cornerCurve = kCACornerCurveContinuous;
            pill.layer.borderColor = (primary ? monoBorder(_accent, 0.90) : [UIColor colorWithWhite:1 alpha:0.18]).CGColor;
            pill.layer.borderWidth = 0.9;
            pill.tag = (NSInteger)(10 + i);
            [card addSubview:pill];

            UILabel *cntL = makeLabel(primary ? 22 : 20, UIFontWeightBold, YES, primary ? _accent : [UIColor colorWithWhite:1 alpha:0.94], NSTextAlignmentNatural);
            cntL.text = [NSString stringWithFormat:@"%lu", (unsigned long)b.count];
            cntL.tag = 1;
            [pill addSubview:cntL];

            UILabel *nmL = makeLabel(primary ? 14.5 : 13.5, UIFontWeightSemibold, NO, primary ? [UIColor colorWithWhite:1 alpha:0.96] : secondaryInk(), NSTextAlignmentNatural);
            nmL.text = primary ? b.name : b.shortName;
            nmL.tag = 2;
            [pill addSubview:nmL];

            NSUInteger segCount = MIN(b.count, (NSUInteger)8);
            for (NSUInteger s = 0; s < segCount; s++) {
                UIView *seg = [UIView new];
                seg.backgroundColor = primary ? _accent : [UIColor colorWithWhite:1 alpha:0.62];
                seg.layer.cornerRadius = 2.5;
                seg.tag = (NSInteger)(20 + s);
                [pill addSubview:seg];
            }
        }
    }
}

#pragma mark - Step 5: Track List (T3-D — Hero Lead Genre Pill + Secondary Tags · +N + Quiet Telemetry)

- (void)sgr_buildTracksList {
    NSArray<SGAlbumTrackSound *> *list = [self sgr_displayedTracks];
    NSString *albumLeadGenre = _sound.genres.firstObject.name;
    __weak SGRAlbumSoundSheet *weakSelf = self;

    for (NSUInteger i = 0; i < list.count; i++) {
        SGAlbumTrackSound *tr = list[i];
        SGRSoundControl *row = [SGRSoundControl new];
        row.tag = (NSInteger)(300 + i);
        row.backgroundColor = cardFill();
        row.layer.cornerRadius = 18;
        row.accessibilityLabel = tr.title.length ? tr.title : [NSString stringWithFormat:@"%lu", (unsigned long)tr.number];
        row.onTap = ^{
            SGRAlbumSoundSheet *strong = weakSelf;
            if (!strong) return;
            strong->_selectedTrack = tr;
            strong->_step = SGRSoundStepTrackDetail;
            [strong sgr_rebuildContentAnimated:YES];
        };
        [_scrollBody addSubview:row];

        UILabel *numL = makeLabel(12, UIFontWeightBold, YES, mutedInk(), NSTextAlignmentNatural);
        numL.text = [NSString stringWithFormat:@"%02lu", (unsigned long)tr.number];
        numL.tag = 1;
        [row addSubview:numL];

        UILabel *titleL = makeLabel(15, UIFontWeightBold, NO, [UIColor colorWithWhite:1 alpha:0.97], NSTextAlignmentNatural);
        titleL.text = tr.title.length ? tr.title : [NSString stringWithFormat:@"#%lu", (unsigned long)tr.number];
        titleL.tag = 2;
        [row addSubview:titleL];

        SGAlbumTagWeight *leadTag = tr.tags.firstObject;
        if (_genreFilter.length) {
            for (SGAlbumTagWeight *t in tr.tags) {
                if ([t.name isEqualToString:_genreFilter]) { leadTag = t; break; }
            }
        }
        if (leadTag) {
            BOOL matchesMain = [leadTag.name isEqualToString:_genreFilter ?: albumLeadGenre];
            UIView *pill = [UIView new];
            pill.userInteractionEnabled = NO;
            pill.backgroundColor = matchesMain ? monoFill(_accent, 0.90) : [UIColor colorWithWhite:1 alpha:0.11];
            pill.layer.cornerRadius = 10;
            pill.layer.cornerCurve = kCACornerCurveContinuous;
            pill.layer.borderColor = (matchesMain ? monoBorder(_accent, 0.90) : [UIColor colorWithWhite:1 alpha:0.22]).CGColor;
            pill.layer.borderWidth = 0.8;
            pill.tag = 3;
            [row addSubview:pill];

            UILabel *pl = makeLabel(11.5, UIFontWeightBold, YES, matchesMain ? _accent : [UIColor colorWithWhite:1 alpha:0.92], NSTextAlignmentCenter);
            pl.text = [NSString stringWithFormat:@"%@ %ld%%", leadTag.shortName, (long)leadTag.percent];
            pl.tag = 1;
            [pill addSubview:pl];
        }

        UIImageView *chev = makeSymbolView([self sgr_isRTL] ? @"chevron.left" : @"chevron.right", 10, UIFontWeightSemibold, [UIColor colorWithWhite:1 alpha:0.44]);
        chev.tag = 4;
        [row addSubview:chev];

        // Row 2: Secondary genres (ranks 2..4) + "· +N" if more tags exist
        NSMutableArray<SGAlbumTagWeight *> *others = [NSMutableArray array];
        for (SGAlbumTagWeight *t in tr.tags) {
            if (t != leadTag) [others addObject:t];
        }
        if (others.count > 0) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            NSUInteger cap = MIN(others.count, (NSUInteger)3);
            for (NSUInteger k = 0; k < cap; k++) {
                [parts addObject:[NSString stringWithFormat:@"%@ %ld%%", others[k].shortName, (long)others[k].percent]];
            }
            if (others.count > 3) [parts addObject:[NSString stringWithFormat:@"+%lu", (unsigned long)(others.count - 3)]];
            UILabel *secL = makeLabel(12, UIFontWeightMedium, YES, secondaryInk(), NSTextAlignmentNatural);
            secL.text = [parts componentsJoinedByString:@" · "];
            secL.tag = 5;
            [row addSubview:secL];
        }

        // Row 3: Quiet monochrome telemetry (BPM · Key · Vocals)
        NSMutableArray<NSString *> *meta = [NSMutableArray array];
        if (tr.bpm > 0) [meta addObject:[NSString stringWithFormat:SGL(@"%ld BPM"), (long)tr.bpm]];
        if (tr.key.length) [meta addObject:tr.key];
        if (tr.vocalPct >= 0) [meta addObject:[NSString stringWithFormat:SGL(@"Vocals %ld%%"), (long)tr.vocalPct]];
        if (meta.count > 0) {
            UILabel *metaL = makeLabel(11.5, UIFontWeightMedium, YES, mutedInk(), NSTextAlignmentNatural);
            metaL.text = [meta componentsJoinedByString:@"  ·  "];
            metaL.tag = 6;
            [row addSubview:metaL];
        }
    }
}

#pragma mark - Step 6: Track Detail (D2 — Mini-Mosaic matching M1 + "Compared to album")

- (void)sgr_buildTrackDetail {
    SGAlbumTrackSound *tr = _selectedTrack;
    if (!tr) return;

    // Header container (tag 400)
    UIView *hdr = [UIView new];
    hdr.tag = 400;
    [_scrollBody addSubview:hdr];

    UILabel *titleL = makeLabel(21, UIFontWeightBold, NO, [UIColor colorWithWhite:1 alpha:0.98], NSTextAlignmentNatural);
    titleL.text = tr.title.length ? tr.title : [NSString stringWithFormat:@"#%lu", (unsigned long)tr.number];
    titleL.tag = 1;
    [hdr addSubview:titleL];

    UILabel *subL = makeLabel(12, UIFontWeightSemibold, YES, mutedInk(), NSTextAlignmentNatural);
    subL.text = [NSString stringWithFormat:SGL(@"%ld of %ld"), (long)tr.number, (long)_sound.tracks.count];
    subL.tag = 2;
    [hdr addSubview:subL];

    SGRSoundControl *playBtn = [SGRSoundControl new];
    playBtn.backgroundColor = _accent;
    playBtn.layer.cornerRadius = 18;
    playBtn.tag = 3;
    playBtn.accessibilityLabel = SGL(@"Play");
    UIImageView *playGlyph = makeSymbolView(@"play.fill", 13, UIFontWeightBold, [UIColor colorWithRed:18.0 / 255.0 green:18.0 / 255.0 blue:22.0 / 255.0 alpha:1.0]);
    playGlyph.tag = 1;
    [playBtn addSubview:playGlyph];
    NSString *albumURI = _albumURI;
    NSString *trackURI = tr.uri;
    NSString *trackTitle = tr.title;
    playBtn.onTap = ^{
        SGPlace *place = [SGPlace placeInContext:albumURI track:trackURI title:trackTitle seconds:0];
        if (!SGPlayPlace(place)) SGPlaySong(trackURI);
    };
    [hdr addSubview:playBtn];

    // Track's own mini-mosaic matching M1 (tag 401)
    NSUInteger tCount = MIN(tr.tags.count, (NSUInteger)6);
    if (tCount > 0) {
        UIView *mosaic = [UIView new];
        mosaic.tag = 401;
        [_scrollBody addSubview:mosaic];
        NSUInteger totalTracks = _sound.tracks.count;
        for (NSUInteger i = 0; i < tCount; i++) {
            SGAlbumTagWeight *tag = tr.tags[i];
            BOOL compact = i >= 4;
            CGFloat strength = MAX(0.16, 1.0 - (CGFloat)i * 0.22);
            UIView *tile = [UIView new];
            tile.backgroundColor = monoFill(_accent, strength);
            tile.layer.cornerRadius = 15;
            tile.layer.cornerCurve = kCACornerCurveContinuous;
            tile.layer.borderColor = monoBorder(_accent, strength).CGColor;
            tile.layer.borderWidth = 0.9;
            tile.tag = (NSInteger)(10 + i);
            [mosaic addSubview:tile];

            CGFloat fs = i == 0 ? 17 : (i == 1 ? 16 : (i < 4 ? 14 : 12.5));
            UILabel *nm = makeLabel(fs, compact ? UIFontWeightSemibold : UIFontWeightBold, NO, [UIColor colorWithWhite:1 alpha:0.97], NSTextAlignmentNatural);
            nm.text = compact ? tag.shortName : tag.name;
            nm.tag = 1;
            [tile addSubview:nm];

            UILabel *pc = makeLabel(compact ? fs - 0.5 : fs - 2.0, UIFontWeightBold, YES, monoText(_accent, strength), compact ? NSTextAlignmentRight : NSTextAlignmentNatural);
            pc.text = [NSString stringWithFormat:@"%ld%%", (long)tag.percent];
            pc.tag = 2;
            [tile addSubview:pc];

            // Highlight tags that are distinctive/rare on this album (< half of tracks, on >=3-track albums)
            if (i < 2 && totalTracks >= 3 && tag.trackCount > 0 && tag.trackCount * 2 <= totalTracks) {
                UILabel *rare = makeLabel(10.5, UIFontWeightSemibold, NO, _accent, NSTextAlignmentRight);
                rare.text = [NSString stringWithFormat:SGL(@"%lu of %lu tracks"), (unsigned long)tag.trackCount, (unsigned long)totalTracks];
                rare.tag = 3;
                [tile addSubview:rare];
            }
        }
    }

    // "Compared to album" card (tag 402)
    BOOL hasTempo = tr.bpm > 0;
    BOOL hasVocal = tr.vocalPct >= 0;
    BOOL hasKey = tr.key.length > 0;
    if (hasTempo || hasVocal || hasKey) {
        UIView *cmp = [UIView new];
        cmp.tag = 402;
        cmp.backgroundColor = cardFill();
        cmp.layer.cornerRadius = 18;
        cmp.layer.cornerCurve = kCACornerCurveContinuous;
        [_scrollBody addSubview:cmp];

        UILabel *ch = makeLabel(12.5, UIFontWeightSemibold, NO, secondaryInk(), NSTextAlignmentNatural);
        ch.text = SGL(@"Compared to album");
        ch.tag = 1;
        [cmp addSubview:ch];

        if (hasTempo) {
            UIView *tRow = [UIView new];
            tRow.tag = 10;
            [cmp addSubview:tRow];
            UILabel *tl = makeLabel(13, UIFontWeightSemibold, NO, [UIColor colorWithWhite:1 alpha:0.95], NSTextAlignmentNatural);
            tl.text = SGL(@"Tempo");
            tl.tag = 1;
            [tRow addSubview:tl];

            NSString *valStr = [NSString stringWithFormat:SGL(@"%ld BPM"), (long)tr.bpm];
            if (_sound.maxBPM > _sound.minBPM) {
                if (tr.bpm == _sound.minBPM) valStr = [NSString stringWithFormat:@"%@ · %@", valStr, SGL(@"slowest")];
                else if (tr.bpm == _sound.maxBPM) valStr = [NSString stringWithFormat:@"%@ · %@", valStr, SGL(@"fastest")];
            }
            UILabel *vl = makeLabel(13, UIFontWeightBold, YES, _accent, NSTextAlignmentRight);
            vl.text = valStr;
            vl.tag = 2;
            [tRow addSubview:vl];

            if (_sound.maxBPM > _sound.minBPM) {
                UIView *track = [UIView new]; track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.14]; track.layer.cornerRadius = 2.5; track.tag = 3; [tRow addSubview:track];
                UIView *tick = [UIView new]; tick.backgroundColor = [UIColor colorWithWhite:1 alpha:0.45]; tick.layer.cornerRadius = 1; tick.tag = 4; [tRow addSubview:tick];
                UIView *dot = [UIView new]; dot.backgroundColor = _accent; dot.layer.cornerRadius = 6; dot.tag = 5; [tRow addSubview:dot];
                UILabel *lMin = makeLabel(10.5, UIFontWeightMedium, YES, mutedInk(), NSTextAlignmentNatural);
                lMin.text = [NSString stringWithFormat:@"%ld", (long)_sound.minBPM]; lMin.tag = 6; [tRow addSubview:lMin];
                UILabel *lMax = makeLabel(10.5, UIFontWeightMedium, YES, mutedInk(), NSTextAlignmentRight);
                lMax.text = [NSString stringWithFormat:SGL(@"%ld BPM"), (long)_sound.maxBPM]; lMax.tag = 7; [tRow addSubview:lMax];
            }
        }

        if (hasVocal) {
            UIView *vRow = [UIView new];
            vRow.tag = 11;
            [cmp addSubview:vRow];
            UILabel *tl = makeLabel(13, UIFontWeightSemibold, NO, [UIColor colorWithWhite:1 alpha:0.95], NSTextAlignmentNatural);
            tl.text = SGL(@"Vocals");
            tl.tag = 1;
            [vRow addSubview:tl];

            NSString *valStr = _sound.maxVocalPct > _sound.minVocalPct
                ? [NSString stringWithFormat:SGL(@"%ld%% (avg %ld%%)"), (long)tr.vocalPct, (long)_sound.meanVocalPct]
                : [NSString stringWithFormat:@"%ld%%", (long)tr.vocalPct];
            UILabel *vl = makeLabel(13, UIFontWeightBold, YES, _accent, NSTextAlignmentRight);
            vl.text = valStr;
            vl.tag = 2;
            [vRow addSubview:vl];

            if (_sound.maxVocalPct > _sound.minVocalPct) {
                UIView *track = [UIView new]; track.backgroundColor = [UIColor colorWithWhite:1 alpha:0.14]; track.layer.cornerRadius = 2.5; track.tag = 3; [vRow addSubview:track];
                UIView *tick = [UIView new]; tick.backgroundColor = [UIColor colorWithWhite:1 alpha:0.45]; tick.layer.cornerRadius = 1; tick.tag = 4; [vRow addSubview:tick];
                UIView *dot = [UIView new]; dot.backgroundColor = _accent; dot.layer.cornerRadius = 6; dot.tag = 5; [vRow addSubview:dot];
                UILabel *lMin = makeLabel(10.5, UIFontWeightMedium, YES, mutedInk(), NSTextAlignmentNatural);
                lMin.text = [NSString stringWithFormat:@"%ld%%", (long)_sound.minVocalPct]; lMin.tag = 6; [vRow addSubview:lMin];
                UILabel *lMax = makeLabel(10.5, UIFontWeightMedium, YES, mutedInk(), NSTextAlignmentRight);
                lMax.text = [NSString stringWithFormat:@"%ld%%", (long)_sound.maxVocalPct]; lMax.tag = 7; [vRow addSubview:lMax];
            }
        }

        if (hasKey) {
            UIView *kRow = [UIView new];
            kRow.tag = 12;
            [cmp addSubview:kRow];
            UILabel *tl = makeLabel(13, UIFontWeightSemibold, NO, [UIColor colorWithWhite:1 alpha:0.95], NSTextAlignmentNatural);
            tl.text = SGL(@"Key");
            tl.tag = 1;
            [kRow addSubview:tl];

            NSString *valStr = tr.key;
            if (_sound.dominantKey.length && _sound.tracks.count > 1) {
                valStr = [tr.key isEqualToString:_sound.dominantKey]
                    ? [NSString stringWithFormat:SGL(@"%@ · matches album"), tr.key]
                    : [NSString stringWithFormat:SGL(@"%@ · album main %@"), tr.key, _sound.dominantKey];
            }
            UILabel *vl = makeLabel(12.5, UIFontWeightSemibold, YES, secondaryInk(), NSTextAlignmentRight);
            vl.text = valStr;
            vl.tag = 2;
            [kRow addSubview:vl];
        }
    }
}

#pragma mark - RTL-Aware Layout

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    BOOL rtl = [self sgr_isRTL];
    _contentHost.frame = self.view.bounds;

    CGFloat pad = 14;
    CGFloat cw = MAX(0, W - pad * 2);
    CGFloat topY = (_step == SGRSoundStepOverview) ? 26 : 56;
    CGFloat safeBottom = self.view.safeAreaInsets.bottom;

    if (!_backButton.hidden) {
        _backButton.frame = rtlRect(rtl, W, 14, 14, 30, 30);
        _backButton.layer.cornerRadius = 15;
    }

    _scroll.frame = CGRectMake(0, topY, W, MAX(0, H - topY));
    CGFloat bodyH = 0;

    if (_step == SGRSoundStepOverview) {
        if (_loading) {
            bodyH = [self sgr_layoutSkeletonWidth:cw pad:pad rtl:rtl];
        } else if (_failed || (!_sound.genres.count && ![self sgr_hasAudioRow])) {
            bodyH = [self sgr_layoutStatusWidth:cw pad:pad];
        } else {
            bodyH = [self sgr_layoutOverviewWidth:cw pad:pad rtl:rtl];
        }
    } else if (_step == SGRSoundStepTracks) {
        bodyH = [self sgr_layoutTracksWidth:cw pad:pad rtl:rtl];
    } else {
        bodyH = [self sgr_layoutDetailWidth:cw pad:pad rtl:rtl];
    }

    CGFloat totalH = bodyH + MAX(16, safeBottom + 6);
    _scrollBody.frame = CGRectMake(0, 0, W, totalH);
    _scroll.contentSize = CGSizeMake(W, totalH);
    _scroll.alwaysBounceVertical = (totalH > _scroll.bounds.size.height + 1);
}

- (CGFloat)sgr_layoutSkeletonWidth:(CGFloat)cw pad:(CGFloat)pad rtl:(BOOL)rtl {
    CGFloat W = cw + pad * 2;
    CGFloat g = 7, hM1 = 68, wExp = 64;
    CGFloat rem = MAX(0, cw - g * 2 - wExp);
    CGFloat w1 = round(rem * 0.56), w2 = rem - w1;
    UIView *b1 = [_scrollBody viewWithTag:101];
    b1.frame = rtlRect(rtl, W, pad, 0, w1, hM1);
    [b1 viewWithTag:1].frame = rtlRect(rtl, w1, 12, 15, MIN(76, w1 - 24), 12);
    [b1 viewWithTag:2].frame = rtlRect(rtl, w1, 12, hM1 - 22, 40, 10);

    UIView *b2 = [_scrollBody viewWithTag:102];
    b2.frame = rtlRect(rtl, W, pad + w1 + g, 0, w2, hM1);
    [b2 viewWithTag:1].frame = rtlRect(rtl, w2, 12, 15, MIN(68, w2 - 24), 11);
    [b2 viewWithTag:2].frame = rtlRect(rtl, w2, 12, hM1 - 22, 34, 10);

    UIView *b3 = [_scrollBody viewWithTag:103];
    b3.frame = rtlRect(rtl, W, pad + w1 + w2 + g * 2, 0, wExp, hM1);
    [b3 viewWithTag:1].frame = CGRectMake(round((wExp - 24) / 2), round((hM1 - 10) / 2), 24, 10);

    CGFloat y = hM1 + 9;
    UIView *audio = [_scrollBody viewWithTag:104];
    audio.frame = CGRectMake(pad, y, cw, 48);
    [audio viewWithTag:1].frame = rtlRect(rtl, cw, 14, 18, 118, 12);
    [audio viewWithTag:2].frame = rtlRect(rtl, cw, cw - 96, 12, 82, 9);
    [audio viewWithTag:3].frame = rtlRect(rtl, cw, cw - 168, 34, 154, 5);

    y += 48 + 9;
    UIView *card = [_scrollBody viewWithTag:105];
    card.frame = CGRectMake(pad, y, cw, 104);
    [card viewWithTag:1].frame = rtlRect(rtl, cw, 14, 13, 72, 10);
    CGFloat iw = MAX(0, cw - 28), gap = 7;
    CGFloat wL = round((iw - gap) * 0.64), wR = iw - gap - wL;
    [card viewWithTag:2].frame = rtlRect(rtl, cw, 14, 34, wL, 56);
    [card viewWithTag:3].frame = rtlRect(rtl, cw, 14 + wL + gap, 34, wR, 56);
    return y + 104;
}

- (CGFloat)sgr_layoutStatusWidth:(CGFloat)cw pad:(CGFloat)pad {
    UIView *box = [_scrollBody viewWithTag:900];
    CGFloat h = _failed ? 114 : 76;
    box.frame = CGRectMake(pad, 0, cw, h);
    [box viewWithTag:1].frame = CGRectMake(16, _failed ? 18 : 16, cw - 32, 40);
    UIView *retry = [box viewWithTag:2];
    if (retry) {
        retry.frame = CGRectMake(round((cw - 140) / 2), 64, 140, 34);
        [retry viewWithTag:1].frame = retry.bounds;
    }
    return h;
}

- (void)sgr_layoutMosaicTileView:(UIView *)tile compact:(BOOL)compact rtl:(BOOL)rtl {
    CGFloat w = tile.bounds.size.width, h = tile.bounds.size.height;
    UILabel *nm = (UILabel *)[tile viewWithTag:1];
    UILabel *pc = (UILabel *)[tile viewWithTag:2];
    UILabel *rare = (UILabel *)[tile viewWithTag:3];
    if (compact) {
        nm.frame = rtlRect(rtl, w, 10, 0, MAX(0, w - 50), h);
        pc.textAlignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
        pc.frame = rtlRect(rtl, w, w - 42, 0, 34, h);
    } else {
        nm.frame = rtlRect(rtl, w, 12, 9, MAX(0, w - 20), 24);
        if (rare) {
            pc.frame = rtlRect(rtl, w, 12, h - 26, 46, 20);
            rare.textAlignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
            rare.frame = rtlRect(rtl, w, 60, h - 26, MAX(0, w - 72), 20);
        } else {
            pc.frame = rtlRect(rtl, w, 12, h - 26, MAX(0, w - 24), 20);
        }
    }
}

- (CGFloat)sgr_layoutOverviewWidth:(CGFloat)cw pad:(CGFloat)pad rtl:(BOOL)rtl {
    CGFloat W = cw + pad * 2;
    CGFloat y = 0;

    UIView *mosaic = [_scrollBody viewWithTag:200];
    if (mosaic) {
        NSUInteger gCount = _sound.genres.count;
        if (!_mosaicExpanded || gCount <= 2) {
            CGFloat g = 7, hM1 = 68;
            mosaic.frame = CGRectMake(pad, y, cw, hM1);
            if (gCount == 1) {
                UIView *t0 = [mosaic viewWithTag:10];
                t0.frame = CGRectMake(0, 0, cw, hM1);
                [self sgr_layoutMosaicTileView:t0 compact:NO rtl:rtl];
            } else if (gCount == 2) {
                CGFloat w1 = round((cw - g) * 0.56), w2 = cw - g - w1;
                UIView *t0 = [mosaic viewWithTag:10], *t1 = [mosaic viewWithTag:11];
                t0.frame = rtlRect(rtl, cw, 0, 0, w1, hM1);
                t1.frame = rtlRect(rtl, cw, w1 + g, 0, w2, hM1);
                [self sgr_layoutMosaicTileView:t0 compact:NO rtl:rtl];
                [self sgr_layoutMosaicTileView:t1 compact:NO rtl:rtl];
            } else {
                CGFloat wExp = 64, rem = MAX(0, cw - g * 2 - wExp);
                CGFloat w1 = round(rem * 0.56), w2 = rem - w1;
                UIView *t0 = [mosaic viewWithTag:10], *t1 = [mosaic viewWithTag:11], *exp = [mosaic viewWithTag:20];
                t0.frame = rtlRect(rtl, cw, 0, 0, w1, hM1);
                t1.frame = rtlRect(rtl, cw, w1 + g, 0, w2, hM1);
                exp.frame = rtlRect(rtl, cw, w1 + w2 + g * 2, 0, wExp, hM1);
                [self sgr_layoutMosaicTileView:t0 compact:NO rtl:rtl];
                [self sgr_layoutMosaicTileView:t1 compact:NO rtl:rtl];
                [exp viewWithTag:1].frame = CGRectMake(0, round(hM1 / 2) - 18, wExp, 20);
                [exp viewWithTag:2].frame = CGRectMake(0, round(hM1 / 2) + 4, wExp, 14);
            }
            y += hM1 + 9;
        } else {
            CGFloat g = 6, my = 0;
            NSUInteger shown = MIN(gCount, (NSUInteger)8);
            // Row 1: top 2
            CGFloat r1H = 72, w1 = round((cw - g) * 0.55), w2 = cw - g - w1;
            UIView *t0 = [mosaic viewWithTag:10], *t1 = [mosaic viewWithTag:11];
            t0.frame = rtlRect(rtl, cw, 0, my, w1, r1H);
            t1.frame = rtlRect(rtl, cw, w1 + g, my, w2, r1H);
            [self sgr_layoutMosaicTileView:t0 compact:NO rtl:rtl];
            [self sgr_layoutMosaicTileView:t1 compact:NO rtl:rtl];
            my += r1H + g;

            // Row 2: #3..#5
            NSUInteger r2Count = MIN(shown - 2, (NSUInteger)3);
            CGFloat r2H = 58;
            CGFloat r2Shares[3] = {0.37, 0.32, 0.31};
            CGFloat rx = 0, r2Avail = cw - g * (CGFloat)(r2Count - 1);
            for (NSUInteger i = 0; i < r2Count; i++) {
                CGFloat tw = (i == r2Count - 1) ? (cw - rx) : (r2Count == 3 ? round(r2Avail * r2Shares[i]) : round(r2Avail / (CGFloat)r2Count));
                UIView *t = [mosaic viewWithTag:(NSInteger)(12 + i)];
                t.frame = rtlRect(rtl, cw, rx, my, tw, r2H);
                [self sgr_layoutMosaicTileView:t compact:NO rtl:rtl];
                rx += tw + g;
            }
            my += r2H + g;

            // Row 3: #6..#8 (compact inline)
            if (shown > 5) {
                NSUInteger r3Count = shown - 5;
                CGFloat r3H = 42, r3x = 0, r3Avail = cw - g * (CGFloat)(r3Count - 1);
                for (NSUInteger i = 0; i < r3Count; i++) {
                    CGFloat tw = (i == r3Count - 1) ? (cw - r3x) : round(r3Avail / (CGFloat)r3Count);
                    UIView *t = [mosaic viewWithTag:(NSInteger)(15 + i)];
                    t.frame = rtlRect(rtl, cw, r3x, my, tw, r3H);
                    [self sgr_layoutMosaicTileView:t compact:YES rtl:rtl];
                    r3x += tw + g;
                }
                my += r3H + g;
            }

            UIView *col = [mosaic viewWithTag:21];
            col.frame = CGRectMake(0, my, cw, 32);
            UILabel *cl = (UILabel *)[col viewWithTag:1];
            CGFloat clW = ceil([cl sizeThatFits:CGSizeMake(cw - 40, 32)].width);
            CGFloat total = clW + 16;
            CGFloat cx = round((cw - total) / 2);
            cl.frame = rtlRect(rtl, cw, cx, 0, clW, 32);
            [col viewWithTag:2].frame = rtlRect(rtl, cw, cx + clW + 4, 0, 12, 32);
            my += 32;

            mosaic.frame = CGRectMake(pad, y, cw, my);
            y += my + 9;
        }
    }

    // Audio Row
    UIView *ar = [_scrollBody viewWithTag:201];
    if (ar) {
        ar.frame = CGRectMake(pad, y, cw, 48);
        UILabel *bpmL = (UILabel *)[ar viewWithTag:1];
        UILabel *vocL = (UILabel *)[ar viewWithTag:2];
        if (vocL) {
            bpmL.frame = rtlRect(rtl, cw, 14, 0, round(cw * 0.46), 48);
            CGFloat bx = round(cw * 0.50), bw = MAX(0, cw - bx - 14);
            vocL.textAlignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
            vocL.frame = rtlRect(rtl, cw, bx, 8, bw, 16);
            [ar viewWithTag:3].frame = rtlRect(rtl, cw, bx, 32, bw, 5);
            CGFloat pct = MAX(0, MIN(100, _sound.meanVocalPct)) / 100.0;
            [ar viewWithTag:4].frame = rtlRect(rtl, cw, bx, 32, round(bw * pct), 5);
        } else {
            bpmL.frame = rtlRect(rtl, cw, 14, 0, cw - 28, 48);
        }
        y += 48 + 9;
    }

    // 4C Track Split Card
    UIView *card = [_scrollBody viewWithTag:202];
    if (card) {
        CGFloat cardH = [self sgr_trackCardHeight];
        card.frame = CGRectMake(pad, y, cw, cardH);
        CGFloat hdrY = cardH < 60 ? round((cardH - 20) / 2) : 8;
        [card viewWithTag:1].frame = rtlRect(rtl, cw, 14, hdrY, 180, 20);
        [card viewWithTag:2].frame = rtlRect(rtl, cw, cw - 26, hdrY, 14, 20);

        UIView *p0 = [card viewWithTag:10], *p1 = [card viewWithTag:11];
        CGFloat iw = MAX(0, cw - 28), gap = 7;
        if (p0 && p1) {
            NSUInteger c0 = _sound.leadBuckets[0].count, c1 = _sound.leadBuckets[1].count;
            CGFloat share = (c0 + c1) > 0 ? (CGFloat)c0 / (CGFloat)(c0 + c1) : 0.6;
            share = MIN(0.70, MAX(0.50, share));
            CGFloat w0 = round((iw - gap) * share), w1 = iw - gap - w0;
            p0.frame = rtlRect(rtl, cw, 14, 34, w0, 56);
            p1.frame = rtlRect(rtl, cw, 14 + w0 + gap, 34, w1, 56);
            [self sgr_layoutBucketPill:p0 count:c0 rtl:rtl];
            [self sgr_layoutBucketPill:p1 count:c1 rtl:rtl];
        } else if (p0) {
            p0.frame = CGRectMake(14, 34, iw, 56);
            [self sgr_layoutBucketPill:p0 count:_sound.leadBuckets.firstObject.count rtl:rtl];
        }
        y += cardH;
    } else if (y > 0) {
        y -= 9;
    }
    (void)W;
    return y;
}

- (void)sgr_layoutBucketPill:(UIView *)pill count:(NSUInteger)count rtl:(BOOL)rtl {
    CGFloat w = pill.bounds.size.width, h = pill.bounds.size.height;
    UILabel *cnt = (UILabel *)[pill viewWithTag:1];
    UILabel *nm = (UILabel *)[pill viewWithTag:2];
    CGFloat cntW = ceil([cnt sizeThatFits:CGSizeMake(48, 28)].width);
    cnt.frame = rtlRect(rtl, w, 12, 8, cntW + 2, 26);
    nm.frame = rtlRect(rtl, w, 12 + cntW + 7, 10, MAX(0, w - cntW - 28), 22);

    NSUInteger segs = MIN(count, (NSUInteger)8);
    if (segs > 0) {
        CGFloat sg = 4, sw = MAX(4, (w - 24 - sg * (CGFloat)(segs - 1)) / (CGFloat)segs);
        for (NSUInteger s = 0; s < segs; s++) {
            [pill viewWithTag:(NSInteger)(20 + s)].frame = rtlRect(rtl, w, 12 + (CGFloat)s * (sw + sg), h - 13, sw, 5);
        }
    }
}

- (CGFloat)sgr_layoutTracksWidth:(CGFloat)cw pad:(CGFloat)pad rtl:(BOOL)rtl {
    NSUInteger count = _sound.tracks.count;
    CGFloat y = 0, rowH = 88, gap = 8;
    for (NSUInteger i = 0; i < count; i++) {
        UIView *row = [_scrollBody viewWithTag:(NSInteger)(300 + i)];
        if (!row) continue;
        row.frame = CGRectMake(pad, y, cw, rowH);

        [row viewWithTag:1].frame = rtlRect(rtl, cw, 13, 13, 22, 20);
        [row viewWithTag:4].frame = rtlRect(rtl, cw, cw - 22, 13, 12, 20);

        CGFloat titleMaxX = cw - 28;
        UIView *pill = [row viewWithTag:3];
        if (pill) {
            UILabel *pl = (UILabel *)[pill viewWithTag:1];
            CGFloat pw = MIN(132, ceil([pl sizeThatFits:CGSizeMake(140, 24)].width) + 18);
            CGFloat px = cw - 28 - pw;
            pill.frame = rtlRect(rtl, cw, px, 11, pw, 24);
            pl.frame = pill.bounds;
            titleMaxX = px - 8;
        }
        [row viewWithTag:2].frame = rtlRect(rtl, cw, 36, 12, MAX(0, titleMaxX - 36), 22);
        [row viewWithTag:5].frame = rtlRect(rtl, cw, 36, 39, MAX(0, cw - 50), 18);
        [row viewWithTag:6].frame = rtlRect(rtl, cw, 36, rowH - 25, MAX(0, cw - 50), 16);
        y += rowH + gap;
    }
    return count ? y - gap : 0;
}

- (CGFloat)sgr_layoutDetailWidth:(CGFloat)cw pad:(CGFloat)pad rtl:(BOOL)rtl {
    SGAlbumTrackSound *tr = _selectedTrack;
    if (!tr) return 0;
    CGFloat y = 0;

    // Header
    UIView *hdr = [_scrollBody viewWithTag:400];
    if (hdr) {
        hdr.frame = CGRectMake(pad, y, cw, 44);
        [hdr viewWithTag:1].frame = rtlRect(rtl, cw, 2, 0, MAX(0, cw - 48), 26);
        [hdr viewWithTag:2].frame = rtlRect(rtl, cw, 2, 26, 140, 16);
        UIView *play = [hdr viewWithTag:3];
        play.frame = rtlRect(rtl, cw, cw - 36, 4, 36, 36);
        [play viewWithTag:1].frame = CGRectOffset(play.bounds, rtl ? -1 : 1, 0);
        y += 44 + 10;
    }

    // Mini-mosaic matching M1
    UIView *mosaic = [_scrollBody viewWithTag:401];
    if (mosaic) {
        NSUInteger n = MIN(tr.tags.count, (NSUInteger)6);
        CGFloat g = 7, my = 0;
        if (n >= 1) {
            CGFloat r1H = 62;
            if (n == 1) {
                UIView *t0 = [mosaic viewWithTag:10];
                t0.frame = CGRectMake(0, my, cw, r1H);
                [self sgr_layoutMosaicTileView:t0 compact:NO rtl:rtl];
            } else {
                CGFloat w1 = round((cw - g) * 0.56), w2 = cw - g - w1;
                UIView *t0 = [mosaic viewWithTag:10], *t1 = [mosaic viewWithTag:11];
                t0.frame = rtlRect(rtl, cw, 0, my, w1, r1H);
                t1.frame = rtlRect(rtl, cw, w1 + g, my, w2, r1H);
                [self sgr_layoutMosaicTileView:t0 compact:NO rtl:rtl];
                [self sgr_layoutMosaicTileView:t1 compact:NO rtl:rtl];
            }
            my += r1H;
        }
        if (n > 2) {
            my += g;
            CGFloat r2H = 50;
            if (n == 3) {
                UIView *t2 = [mosaic viewWithTag:12];
                t2.frame = CGRectMake(0, my, cw, r2H);
                [self sgr_layoutMosaicTileView:t2 compact:NO rtl:rtl];
            } else {
                CGFloat w3 = round((cw - g) * 0.54), w4 = cw - g - w3;
                UIView *t2 = [mosaic viewWithTag:12], *t3 = [mosaic viewWithTag:13];
                t2.frame = rtlRect(rtl, cw, 0, my, w3, r2H);
                t3.frame = rtlRect(rtl, cw, w3 + g, my, w4, r2H);
                [self sgr_layoutMosaicTileView:t2 compact:NO rtl:rtl];
                [self sgr_layoutMosaicTileView:t3 compact:NO rtl:rtl];
            }
            my += r2H;
        }
        if (n > 4) {
            my += g;
            CGFloat r3H = 40;
            if (n == 5) {
                UIView *t4 = [mosaic viewWithTag:14];
                t4.frame = CGRectMake(0, my, cw, r3H);
                [self sgr_layoutMosaicTileView:t4 compact:YES rtl:rtl];
            } else {
                CGFloat w5 = round((cw - g) * 0.50), w6 = cw - g - w5;
                UIView *t4 = [mosaic viewWithTag:14], *t5 = [mosaic viewWithTag:15];
                t4.frame = rtlRect(rtl, cw, 0, my, w5, r3H);
                t5.frame = rtlRect(rtl, cw, w5 + g, my, w6, r3H);
                [self sgr_layoutMosaicTileView:t4 compact:YES rtl:rtl];
                [self sgr_layoutMosaicTileView:t5 compact:YES rtl:rtl];
            }
            my += r3H;
        }
        mosaic.frame = CGRectMake(pad, y, cw, my);
        y += my + 10;
    }

    // "Compared to album" card
    UIView *cmp = [_scrollBody viewWithTag:402];
    if (cmp) {
        CGFloat cy = 12;
        [cmp viewWithTag:1].frame = rtlRect(rtl, cw, 14, cy, cw - 28, 18);
        cy += 24;

        CGFloat lw = MAX(0, cw - 28);
        UIView *tRow = [cmp viewWithTag:10];
        if (tRow) {
            BOOL hasRange = _sound.maxBPM > _sound.minBPM;
            CGFloat rh = hasRange ? 54 : 26;
            tRow.frame = CGRectMake(14, cy, lw, rh);
            [self sgr_layoutRangeRow:tRow width:lw hasRange:hasRange
                                norm:hasRange ? (CGFloat)(tr.bpm - _sound.minBPM) / (CGFloat)(_sound.maxBPM - _sound.minBPM) : 0.5
                                mean:hasRange ? (CGFloat)(_sound.meanBPM - _sound.minBPM) / (CGFloat)(_sound.maxBPM - _sound.minBPM) : 0.5
                                 rtl:rtl];
            cy += rh + 4;
        }

        UIView *vRow = [cmp viewWithTag:11];
        if (vRow) {
            BOOL hasRange = _sound.maxVocalPct > _sound.minVocalPct;
            CGFloat rh = hasRange ? 54 : 26;
            vRow.frame = CGRectMake(14, cy, lw, rh);
            [self sgr_layoutRangeRow:vRow width:lw hasRange:hasRange
                                norm:hasRange ? (CGFloat)(tr.vocalPct - _sound.minVocalPct) / (CGFloat)(_sound.maxVocalPct - _sound.minVocalPct) : 0.5
                                mean:hasRange ? (CGFloat)(_sound.meanVocalPct - _sound.minVocalPct) / (CGFloat)(_sound.maxVocalPct - _sound.minVocalPct) : 0.5
                                 rtl:rtl];
            cy += rh + 4;
        }

        UIView *kRow = [cmp viewWithTag:12];
        if (kRow) {
            kRow.frame = CGRectMake(14, cy, lw, 26);
            [kRow viewWithTag:1].frame = rtlRect(rtl, lw, 0, 2, 110, 20);
            UILabel *vl = (UILabel *)[kRow viewWithTag:2];
            vl.textAlignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
            vl.frame = rtlRect(rtl, lw, 108, 2, MAX(0, lw - 108), 20);
            cy += 28;
        }

        cy += 8;
        cmp.frame = CGRectMake(pad, y, cw, cy);
        y += cy;
    }
    return y;
}

- (void)sgr_layoutRangeRow:(UIView *)row width:(CGFloat)lw hasRange:(BOOL)hasRange norm:(CGFloat)norm mean:(CGFloat)mean rtl:(BOOL)rtl {
    [row viewWithTag:1].frame = rtlRect(rtl, lw, 0, 0, 100, 18);
    UILabel *vl = (UILabel *)[row viewWithTag:2];
    vl.textAlignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
    vl.frame = rtlRect(rtl, lw, 96, 0, MAX(0, lw - 96), 18);
    if (!hasRange) return;

    CGFloat ty = 24, th = 5;
    [row viewWithTag:3].frame = CGRectMake(0, ty, lw, th);
    CGFloat clampedMean = MIN(0.98, MAX(0.02, mean));
    CGFloat meanX = rtl ? lw * (1.0 - clampedMean) : lw * clampedMean;
    [row viewWithTag:4].frame = CGRectMake(round(meanX) - 1, ty - 3, 2, th + 6);

    CGFloat dotR = 6, clampedNorm = MIN(1.0, MAX(0.0, norm));
    CGFloat rawX = rtl ? lw * (1.0 - clampedNorm) : lw * clampedNorm;
    CGFloat dx = MAX(dotR, MIN(lw - dotR, rawX));
    [row viewWithTag:5].frame = CGRectMake(dx - dotR, ty + th / 2.0 - dotR, dotR * 2, dotR * 2);

    [row viewWithTag:6].frame = rtlRect(rtl, lw, 0, ty + 10, 90, 16);
    UILabel *lMax = (UILabel *)[row viewWithTag:7];
    lMax.textAlignment = rtl ? NSTextAlignmentLeft : NSTextAlignmentRight;
    lMax.frame = rtlRect(rtl, lw, lw - 90, ty + 10, 90, 16);
}

@end

void SGRAlbumShowSound(UIView *page, NSString *albumURI, UIColor *fieldColor) {
    if (!page || ![albumURI hasPrefix:@"spotify:album:"]) return;
    UIViewController *top = SGTopController();
    if (!top || [top isKindOfClass:SGRAlbumSoundSheet.class]) return;

    SGRAlbumSoundSheet *sheetVC = [[SGRAlbumSoundSheet alloc] initWithAlbumURI:albumURI accent:SGRAlbumSoundAccent(fieldColor)];
    SGPresentDark(sheetVC);
    UISheetPresentationController *sheet = sheetVC.sheetPresentationController;
    __weak SGRAlbumSoundSheet *weakVC = sheetVC;
    sheet.detents = @[
        [UISheetPresentationControllerDetent customDetentWithIdentifier:kSoundDetentID resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            SGRAlbumSoundSheet *strong = weakVC;
            return strong ? [strong preferredSheetHeightForMax:context.maximumDetentValue] : 300;
        }]
    ];
    sheet.prefersGrabberVisible = YES;
    sheet.prefersEdgeAttachedInCompactHeight = YES;
    if (SGBelowiOS26()) sheet.preferredCornerRadius = SGRSheetCornerRadius();
    [top presentViewController:sheetVC animated:YES completion:nil];
}
