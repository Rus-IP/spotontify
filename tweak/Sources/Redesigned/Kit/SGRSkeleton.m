#import "SGRSkeleton.h"
#import "SGRTokens.h"
#import "SGRHeaderInfo.h"

// Grey on black, as the Music app's own placeholders: the shapes a step lighter than the picture's place, so a
// row reads as a row over it. Both strictly above 0.10: a grey at or under it is Spotify's base surface to the
// AMOLED hook (SGRAmoled.x, CAGradientLayer -setColors:), which would paint the picture's place black.
static const CGFloat kShapeWhite = 0.17, kPictureWhite = 0.11;
static const CGFloat kPictureFade = 96;   // the picture's bottom stretch that fades into the field
static const CGFloat kSquareRadius = 4;
static const CGFloat kPlayWidth = 160, kRoundPlay = 56, kRowAbove = 16;
static NSString *const kShimmerKey = @"sgr.skeleton.shimmer";

CGFloat SGRSkeletonSafeTop(UIView *view) {
    CGFloat top = view.safeAreaInsets.top;
    if (top > 0) return top;
    top = view.window.safeAreaInsets.top;
    if (top > 0) return top;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow && w.safeAreaInsets.top > 0) return w.safeAreaInsets.top;
        }
        for (UIWindow *w in ws.windows) {
            if (w.safeAreaInsets.top > 0) return w.safeAreaInsets.top;
        }
    }
    return 47;
}

static NSDictionary *stillActions(void) {
    static NSDictionary *none;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNull *off = NSNull.null;
        none = @{@"bounds": off, @"position": off, @"frame": off, @"backgroundColor": off, @"hidden": off,
                 @"cornerRadius": off, @"colors": off, @"locations": off, @"opacity": off};
    });
    return none;
}

@implementation SGRSkeleton {
    BOOL _drawn;
    CAGradientLayer *_shimmer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    return self;
}

- (BOOL)drawn {
    return _drawn;
}

- (CGColorRef)resolvedShapeColor {
    return (_shapeColor ?: [UIColor colorWithWhite:kShapeWhite alpha:1]).CGColor;
}

- (void)setShapeColor:(UIColor *)shapeColor {
    _shapeColor = shapeColor;
    CGColorRef resolved = [self resolvedShapeColor];
    for (CALayer *layer in self.layer.sublayers) {
        if (layer == _shimmer || [layer isKindOfClass:CAGradientLayer.class]) continue;
        layer.backgroundColor = resolved;
    }
}

- (void)stopShimmer {
    [_shimmer removeAnimationForKey:kShimmerKey];
    _shimmer.hidden = YES;
}

- (void)startShimmerIfNeeded {
    if (!_drawn || !self.window || SGRReduceMotion() || CGRectIsEmpty(self.bounds)) {
        [self stopShimmer];
        return;
    }
    if (!_shimmer) {
        _shimmer = [CAGradientLayer layer];
        _shimmer.actions = stillActions();
        _shimmer.zPosition = 10;
        _shimmer.startPoint = CGPointMake(0, 0.5);
        _shimmer.endPoint = CGPointMake(1, 0.5);
        CGColorRef clear = [UIColor colorWithWhite:1 alpha:0].CGColor;
        CGColorRef glow = [UIColor colorWithWhite:1 alpha:0.07].CGColor;
        _shimmer.colors = @[(__bridge id)clear, (__bridge id)glow, (__bridge id)clear];
        _shimmer.locations = @[@(-0.4), @(-0.2), @0];
    }
    if (_shimmer.superlayer != self.layer) [self.layer addSublayer:_shimmer];
    if (!CGRectEqualToRect(_shimmer.frame, self.bounds)) _shimmer.frame = self.bounds;
    _shimmer.hidden = NO;
    if ([_shimmer animationForKey:kShimmerKey]) return;
    CABasicAnimation *sweep = [CABasicAnimation animationWithKeyPath:@"locations"];
    sweep.fromValue = @[@(-0.5), @(-0.25), @0];
    sweep.toValue = @[@1, @1.25, @1.5];
    sweep.duration = 1.35;
    sweep.repeatCount = HUGE_VALF;
    sweep.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    sweep.removedOnCompletion = NO;
    [_shimmer addAnimation:sweep forKey:kShimmerKey];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_shimmer && !CGRectEqualToRect(_shimmer.frame, self.bounds)) _shimmer.frame = self.bounds;
    if (_drawn && self.window) [self startShimmerIfNeeded];
}

- (void)willMoveToWindow:(UIWindow *)newWindow {
    [super willMoveToWindow:newWindow];
    if (!newWindow) [self stopShimmer];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self startShimmerIfNeeded];
}

- (void)clear {
    [self stopShimmer];
    for (CALayer *layer in [self.layer.sublayers copy]) {
        if (layer != _shimmer) [layer removeFromSuperlayer];
    }
    _actionRowY = 0;
    _actionCount = 0;
    _hasEditorialNote = NO;
    _hasCurationChips = NO;
    _rowsTopOverride = 0;
    _drawn = NO;
}

- (void)addPictureTo:(CGFloat)bottom {
    if (bottom <= 0) return;
    CAGradientLayer *picture = [CAGradientLayer layer];
    picture.actions = stillActions();
    picture.frame = CGRectMake(0, 0, self.bounds.size.width, bottom);
    CGColorRef on = _shapeColor ? [UIColor colorWithWhite:1 alpha:0.08].CGColor : [UIColor colorWithWhite:kPictureWhite alpha:1].CGColor;
    CGColorRef off = _shapeColor ? [UIColor colorWithWhite:1 alpha:0].CGColor : [UIColor colorWithWhite:kPictureWhite alpha:0].CGColor;
    picture.colors = @[(__bridge id)on, (__bridge id)on, (__bridge id)off];
    picture.locations = @[@0, @(MAX(0, (bottom - kPictureFade) / bottom)), @1];
    [self.layer insertSublayer:picture atIndex:0];
    _drawn = YES;
}

- (void)addShape:(CGRect)frame radius:(CGFloat)radius {
    if (CGRectIsEmpty(frame)) return;
    CALayer *shape = [CALayer layer];
    shape.actions = stillActions();
    shape.frame = frame;
    shape.cornerRadius = radius;
    shape.cornerCurve = kCACornerCurveContinuous;
    shape.backgroundColor = [self resolvedShapeColor];
    [self.layer addSublayer:shape];
    _drawn = YES;
}

- (void)addCenteredBarAtY:(CGFloat)y width:(CGFloat)width height:(CGFloat)height {
    CGFloat x = round((self.bounds.size.width - width) / 2);
    [self addShape:CGRectMake(x, round(y), round(width), round(height)) radius:height / 2];
}

- (void)drawHeader:(SGRSkeletonHeaderStyle)style
           safeTop:(CGFloat)safeTop
      headerHeight:(CGFloat)headerHeight
         fullBleed:(BOOL)fullBleed
        artistLogo:(BOOL)artistLogo
         showsTabs:(BOOL)showsTabs
         rowsStart:(CGFloat *)outRowsTop {
    CGFloat width = self.bounds.size.width;
    if (width < 1) return;
    CGFloat top = safeTop > 0 ? safeTop : 47;
    CGFloat side = SGRActionHeight;
    CGFloat bottom = headerHeight;

    CGFloat gap = SGRActionSpacing;
    if (style == SGRSkeletonHeaderCompact) {
        if (bottom <= 0) bottom = round(top + 184);
        CGFloat rowY = bottom - SGRHeaderInfoBottom - side;
        CGFloat playW = MIN(kPlayWidth, MAX(80, width - 2 * (20 + side + gap)));
        CGFloat playX = round((width - playW) / 2);
        [self addShape:CGRectMake(playX - gap - side, rowY, side, side) radius:side / 2];
        [self addShape:CGRectMake(playX, rowY, playW, side) radius:side / 2];
        [self addShape:CGRectMake(playX + playW + gap, rowY, side, side) radius:side / 2];

        CGFloat metaY = rowY - kRowAbove - 11;
        [self addCenteredBarAtY:metaY width:round(width * 0.30) height:11];
        CGFloat titleY = metaY - 12 - 18;
        [self addCenteredBarAtY:titleY width:round(width * 0.44) height:18];

        if (outRowsTop) *outRowsTop = bottom + 8;
        [self startShimmerIfNeeded];
        return;
    }

    if (style == SGRSkeletonHeaderArtist) {
        if (bottom <= 0) bottom = round(top + width + 61);
        [self addPictureTo:MAX(120, bottom - 67)];

        CGFloat rowY = bottom - SGRHeaderInfoBottom - kRoundPlay;
        CGFloat discX = round((width - kRoundPlay) / 2);
        CGFloat inset = (kRoundPlay - side) / 2;
        [self addShape:CGRectMake(discX - gap - side, rowY + inset, side, side) radius:side / 2];
        [self addShape:CGRectMake(discX, rowY, kRoundPlay, kRoundPlay) radius:kRoundPlay / 2];
        [self addShape:CGRectMake(discX + kRoundPlay + gap, rowY + inset, side, side) radius:side / 2];

        CGFloat metaY = rowY - kRowAbove - 11;
        [self addCenteredBarAtY:metaY width:round(width * 0.38) height:11];
        CGFloat titleH = artistLogo ? 28 : 20;
        CGFloat titleW = round(width * (artistLogo ? 0.46 : 0.54));
        CGFloat titleY = metaY - (artistLogo ? 14 : 10) - titleH;
        [self addCenteredBarAtY:titleY width:titleW height:titleH];

        CGFloat cursor = bottom;
        if (showsTabs) {
            CGFloat tabY = cursor + 14;
            CGFloat x = SGRSideMargin;
            CGFloat tabWidths[3] = {54, 52, 54};
            for (int i = 0; i < 3; i++) {
                [self addShape:CGRectMake(x, tabY, tabWidths[i], 14) radius:7];
                x += tabWidths[i] + 24;
            }
            cursor += 44;
        }
        // Section heading ("Popular") above the first track row.
        [self addShape:CGRectMake(SGRSideMargin, cursor + 24, 108, 18) radius:9];
        if (outRowsTop) *outRowsTop = cursor + 64;
        [self startShimmerIfNeeded];
        return;
    }

    // SGRSkeletonHeaderMedia (Album / Playlist: 3 or 4 button centered row)
    // and SGRSkeletonHeaderShow (Show / Podcast: Info + round Play + Trailing).
    BOOL isShow = (style == SGRSkeletonHeaderShow);
    if (bottom <= 0) bottom = round(top + width * 0.90 + 44);
    CGFloat rowHeight = isShow ? kRoundPlay : side;
    CGFloat rowY = (!isShow && _actionRowY > 0) ? _actionRowY : (bottom - SGRHeaderInfoBottom - rowHeight);

    CGFloat metaY = rowY - kRowAbove - 13;
    CGFloat creatorY = metaY - 6 - 18;
    CGFloat titleY = creatorY - 6 - 22;

    if (fullBleed) {
        [self addPictureTo:MAX(120, titleY + SGRHeaderInfoTitleRise)];
    } else {
        CGFloat squareTop = round(top + 16);
        CGFloat available = MAX(120, titleY - 20 - squareTop);
        CGFloat squareSide = round(MIN(MIN(248, width * 0.58), available));
        CGFloat squareX = round((width - squareSide) / 2);
        [self addShape:CGRectMake(squareX, squareTop, squareSide, squareSide) radius:kSquareRadius];
    }

    [self addCenteredBarAtY:titleY width:round(width * 0.56) height:22];
    // Creator avatar dot (22x22) + creator name (height 14) centered together.
    CGFloat face = 22, faceGap = 8, creatorW = round(width * 0.24);
    CGFloat creatorX = round((width - (face + faceGap + creatorW)) / 2);
    [self addShape:CGRectMake(creatorX, creatorY - 2, face, face) radius:face / 2];
    [self addShape:CGRectMake(creatorX + face + faceGap, creatorY + 2, creatorW, 14) radius:7];
    [self addCenteredBarAtY:metaY width:round(width * 0.40) height:12];

    if (isShow) {
        CGFloat discX = round((width - kRoundPlay) / 2);
        CGFloat inset = (kRoundPlay - side) / 2;
        [self addShape:CGRectMake(discX - gap - side, rowY + inset, side, side) radius:side / 2];
        [self addShape:CGRectMake(discX, rowY, kRoundPlay, kRoundPlay) radius:kRoundPlay / 2];
        [self addShape:CGRectMake(discX + kRoundPlay + gap, rowY + inset, side, side) radius:side / 2];
    } else {
        NSUInteger count = (_actionCount == 3) ? 3 : 4;
        if (count == 3) {
            // Centered 3-button row for own playlists: [shuffle 48] [play 160] [trailing 48].
            CGFloat playW = MIN(kPlayWidth, MAX(80, width - 40 - 2 * (side + gap)));
            CGFloat totalW = 2 * side + playW + 2 * gap;
            CGFloat x = round((width - totalW) / 2);
            [self addShape:CGRectMake(x, rowY, side, side) radius:side / 2];
            x += side + gap;
            [self addShape:CGRectMake(x, rowY, playW, side) radius:side / 2];
            x += playW + gap;
            [self addShape:CGRectMake(x, rowY, side, side) radius:side / 2];
        } else {
            // Centered 4-button row matching SGRHeaderInfo: [shuffle 48] [play 160] [trailing 48] [download 48].
            CGFloat playW = MIN(kPlayWidth, MAX(80, width - 40 - 3 * (side + gap)));
            CGFloat totalW = 3 * side + playW + 3 * gap;
            CGFloat x = round((width - totalW) / 2);
            [self addShape:CGRectMake(x, rowY, side, side) radius:side / 2];
            x += side + gap;
            [self addShape:CGRectMake(x, rowY, playW, side) radius:side / 2];
            x += playW + gap;
            [self addShape:CGRectMake(x, rowY, side, side) radius:side / 2];
            x += side + gap;
            [self addShape:CGRectMake(x, rowY, side, side) radius:side / 2];
        }
    }

    CGFloat rowsTop = bottom + 8;
    if (!isShow && _hasEditorialNote) {
        CGFloat noteY = rowY + side + 14;
        [self addCenteredBarAtY:noteY width:round(width * 0.72) height:11];
        [self addCenteredBarAtY:noteY + 16 width:round(width * 0.34) height:11];
        rowsTop = MAX(rowsTop, noteY + 16 + 11 + 14);
    }
    if (!isShow && _hasCurationChips) {
        static const CGFloat kChipWidths[4] = {77, 68, 72, 118};
        CGFloat chipY = bottom + 16;
        BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        CGFloat x = rtl ? width - SGRSideMargin : SGRSideMargin;
        for (int i = 0; i < 4; i++) {
            CGFloat w = kChipWidths[i];
            CGFloat chipX = rtl ? x - w : x;
            [self addShape:CGRectMake(chipX, chipY, w, 32) radius:16];
            x += rtl ? -(w + 8) : (w + 8);
        }
        rowsTop += 52;
    }

    if (outRowsTop) *outRowsTop = _rowsTopOverride > 0 ? _rowsTopOverride : rowsTop;
    [self startShimmerIfNeeded];
}

- (void)addRowsFromY:(CGFloat)top
           rowHeight:(CGFloat)rowHeight
           thumbSize:(CGFloat)thumbSize
         thumbRadius:(CGFloat)thumbRadius
       leadingNumber:(BOOL)leadingNumber
            twoLines:(BOOL)twoLines {
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    if (width < 1 || rowHeight < 1 || top >= height) return;
    static const CGFloat kTitleShares[4] = {0.62, 0.48, 0.70, 0.54};
    static const CGFloat kSubShares[4] = {0.38, 0.30, 0.44, 0.34};
    CGFloat side = SGRSideMargin;
    CGFloat textX = side;
    if (thumbSize > 0) textX = side + thumbSize + 12;
    else if (leadingNumber) textX = side + 20 + 12;
    CGFloat textRoom = MAX(40, width - textX - side - 28);

    NSUInteger index = 0;
    for (CGFloat y = top; y < height; y += rowHeight, index++) {
        CGFloat middle = y + rowHeight / 2;
        if (thumbSize > 0) {
            CGFloat inset = round((rowHeight - thumbSize) / 2);
            [self addShape:CGRectMake(side, y + inset, thumbSize, thumbSize) radius:thumbRadius];
        } else if (leadingNumber) {
            [self addShape:CGRectMake(side + 2, round(middle - 6), 16, 12) radius:4];
        }
        CGFloat titleW = round(textRoom * kTitleShares[index % 4]);
        if (twoLines) {
            CGFloat subW = round(textRoom * kSubShares[index % 4]);
            [self addShape:CGRectMake(textX, round(middle - 14), titleW, 12) radius:6];
            [self addShape:CGRectMake(textX, round(middle + 4), subW, 10) radius:5];
        } else {
            [self addShape:CGRectMake(textX, round(middle - 6.5), titleW, 13) radius:6.5];
        }
    }
    [self startShimmerIfNeeded];
}

- (void)addGridFromY:(CGFloat)top columns:(NSUInteger)columns {
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    if (width < 1 || columns == 0 || top >= height) return;
    CGFloat side = SGRSideMargin, gap = 16;
    CGFloat cardW = floor((width - 2 * side - (CGFloat)(columns - 1) * gap) / (CGFloat)columns);
    if (cardW < 24) return;
    CGFloat rowPitch = cardW + 48;
    NSUInteger row = 0;
    for (CGFloat y = top + 8; y < height; y += rowPitch, row++) {
        for (NSUInteger col = 0; col < columns; col++) {
            CGFloat x = side + (CGFloat)col * (cardW + gap);
            [self addShape:CGRectMake(x, y, cardW, cardW) radius:SGRRadiusCover];
            CGFloat titleW = round(cardW * (((row + col) % 2) ? 0.72 : 0.86));
            CGFloat subW = round(cardW * (((row + col) % 2) ? 0.56 : 0.48));
            [self addShape:CGRectMake(x, y + cardW + 10, titleW, 11) radius:5.5];
            [self addShape:CGRectMake(x, y + cardW + 26, subW, 9) radius:4.5];
        }
    }
    [self startShimmerIfNeeded];
}

- (void)addBrowseFromY:(CGFloat)top {
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    if (width < 1 || top >= height) return;
    CGFloat side = SGRSideMargin, gap = 12;
    CGFloat cardW = floor((width - 2 * side - gap) / 2);
    if (cardW < 24) return;
    CGFloat cardH = 108;
    CGFloat headingW = MIN(140, width - 2 * side);
    CGFloat headingH = 20;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat headingX = rtl ? width - side - headingW : side;

    CGFloat y = top + 8;
    for (int row = 0; row < 2 && y < height; row++) {
        [self addShape:CGRectMake(side, y, cardW, cardH) radius:SGRRadiusCard];
        [self addShape:CGRectMake(side + cardW + gap, y, cardW, cardH) radius:SGRRadiusCard];
        y += cardH + (row == 0 ? 12 : 24);
    }
    if (y >= height) {
        [self startShimmerIfNeeded];
        return;
    }
    [self addShape:CGRectMake(headingX, y, headingW, headingH) radius:6];
    y += headingH + 14;

    if (y < height) {
        [self addShape:CGRectMake(side, y, cardW, cardH) radius:SGRRadiusCard];
        [self addShape:CGRectMake(side + cardW + gap, y, cardW, cardH) radius:SGRRadiusCard];
        y += cardH + 24;
    }
    if (y + headingH + 14 + 40 < height) {
        CGFloat secondW = MIN(124, width - 2 * side);
        CGFloat secondX = rtl ? width - side - secondW : side;
        [self addShape:CGRectMake(secondX, y, secondW, headingH) radius:6];
        y += headingH + 14;
    }
    while (y < height) {
        [self addShape:CGRectMake(side, y, cardW, cardH) radius:SGRRadiusCard];
        [self addShape:CGRectMake(side + cardW + gap, y, cardW, cardH) radius:SGRRadiusCard];
        y += cardH + 12;
    }
    [self startShimmerIfNeeded];
}

- (void)addFriendSlotsFromX:(CGFloat)startX
                      count:(NSUInteger)count
                  itemWidth:(CGFloat)itemWidth
                        gap:(CGFloat)gap
                   ringSize:(CGFloat)ringSize
                   faceSize:(CGFloat)faceSize {
    CGFloat x = startX;
    CGFloat faceY = round((ringSize - faceSize) / 2);
    CGFloat nameY = ringSize + 13;
    CGFloat detailY = nameY + 17;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat faceX = x + round((itemWidth - faceSize) / 2);
        [self addShape:CGRectMake(faceX, faceY, faceSize, faceSize) radius:faceSize / 2];
        CGFloat nameW = (i % 2) ? 44 : 52;
        CGFloat detailW = (i % 2) ? 38 : 34;
        [self addShape:CGRectMake(x + round((itemWidth - nameW) / 2), nameY, nameW, 10) radius:5];
        [self addShape:CGRectMake(x + round((itemWidth - detailW) / 2), detailY, detailW, 9) radius:4.5];
        x += itemWidth + gap;
    }
    [self startShimmerIfNeeded];
}

@end
