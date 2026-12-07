#import "SGRSkeleton.h"
#import "SGRTokens.h"
#import "SGRHeaderInfo.h"

// Grey on black, as the Music app's own placeholders: the shapes a step lighter than the picture's place, so a
// row reads as a row over it. Both strictly above 0.10: a grey at or under it is Spotify's base surface to the
// AMOLED hook (SGRAmoled.x, CAGradientLayer -setColors:), which would paint the picture's place black.
static const CGFloat kShapeWhite = 0.17, kPictureWhite = 0.11;
static const CGFloat kPictureFade = 96;   // the picture's bottom stretch that fades into the field
static const CGFloat kSquareRadius = 4;
static const CGFloat kPlayWidth = 148, kRoundPlay = 56, kRowSpacing = 16, kRowAbove = 16;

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
                 @"cornerRadius": off, @"colors": off, @"locations": off};
    });
    return none;
}

@implementation SGRSkeleton {
    BOOL _drawn;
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

- (void)clear {
    for (CALayer *layer in [self.layer.sublayers copy]) [layer removeFromSuperlayer];
    _drawn = NO;
}

- (void)addPictureTo:(CGFloat)bottom {
    if (bottom <= 0) return;
    CAGradientLayer *picture = [CAGradientLayer layer];
    picture.actions = stillActions();
    picture.frame = CGRectMake(0, 0, self.bounds.size.width, bottom);
    CGColorRef on = [UIColor colorWithWhite:kPictureWhite alpha:1].CGColor;
    CGColorRef off = [UIColor colorWithWhite:kPictureWhite alpha:0].CGColor;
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

    if (style == SGRSkeletonHeaderCompact) {
        if (bottom <= 0) bottom = round(top + 184);
        CGFloat rowY = bottom - SGRHeaderInfoBottom - side;
        CGFloat playW = MIN(kPlayWidth, MAX(80, width - 2 * (20 + side + kRowSpacing)));
        CGFloat playX = round((width - playW) / 2);
        [self addShape:CGRectMake(playX - kRowSpacing - side, rowY, side, side) radius:side / 2];
        [self addShape:CGRectMake(playX, rowY, playW, side) radius:side / 2];
        [self addShape:CGRectMake(playX + playW + kRowSpacing, rowY, side, side) radius:side / 2];

        CGFloat metaY = rowY - kRowAbove - 11;
        [self addCenteredBarAtY:metaY width:round(width * 0.30) height:11];
        CGFloat titleY = metaY - 12 - 18;
        [self addCenteredBarAtY:titleY width:round(width * 0.44) height:18];

        if (outRowsTop) *outRowsTop = bottom + 8;
        return;
    }

    if (style == SGRSkeletonHeaderArtist) {
        if (bottom <= 0) bottom = round(top + width + 61);
        [self addPictureTo:MAX(120, bottom - 67)];

        CGFloat rowY = bottom - SGRHeaderInfoBottom - kRoundPlay;
        CGFloat discX = round((width - kRoundPlay) / 2);
        CGFloat inset = (kRoundPlay - side) / 2;
        [self addShape:CGRectMake(discX - kRowSpacing - side, rowY + inset, side, side) radius:side / 2];
        [self addShape:CGRectMake(discX, rowY, kRoundPlay, kRoundPlay) radius:kRoundPlay / 2];
        [self addShape:CGRectMake(discX + kRoundPlay + kRowSpacing, rowY + inset, side, side) radius:side / 2];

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
        return;
    }

    // SGRSkeletonHeaderMedia (Album / Show / Playlist)
    if (bottom <= 0) bottom = round(top + width * 0.90 + 44);
    CGFloat rowY = bottom - SGRHeaderInfoBottom - side;
    CGFloat playW = MIN(kPlayWidth, MAX(80, width - 2 * (20 + side + kRowSpacing)));
    CGFloat playX = round((width - playW) / 2);

    CGFloat metaY = rowY - kRowAbove - 10;
    CGFloat creatorY = metaY - 12 - 14;
    CGFloat titleY = creatorY - 10 - 18;

    if (fullBleed) {
        [self addPictureTo:MAX(120, titleY + SGRHeaderInfoTitleRise)];
    } else {
        CGFloat squareTop = round(top + 16);
        CGFloat available = MAX(120, titleY - 20 - squareTop);
        CGFloat squareSide = round(MIN(MIN(248, width * 0.58), available));
        CGFloat squareX = round((width - squareSide) / 2);
        [self addShape:CGRectMake(squareX, squareTop, squareSide, squareSide) radius:kSquareRadius];
    }

    [self addCenteredBarAtY:titleY width:round(width * 0.56) height:18];
    // Creator avatar dot + creator name centered together.
    CGFloat face = 18, gap = 8, creatorW = round(width * 0.24);
    CGFloat creatorX = round((width - (face + gap + creatorW)) / 2);
    [self addShape:CGRectMake(creatorX, creatorY - 2, face, face) radius:face / 2];
    [self addShape:CGRectMake(creatorX + face + gap, creatorY, creatorW, 13) radius:6.5];
    [self addCenteredBarAtY:metaY width:round(width * 0.40) height:10];

    [self addShape:CGRectMake(playX - kRowSpacing - side, rowY, side, side) radius:side / 2];
    [self addShape:CGRectMake(playX, rowY, playW, side) radius:side / 2];
    [self addShape:CGRectMake(playX + playW + kRowSpacing, rowY, side, side) radius:side / 2];

    if (outRowsTop) *outRowsTop = bottom + 8;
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
}

@end
