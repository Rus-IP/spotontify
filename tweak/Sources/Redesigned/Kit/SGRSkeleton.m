#import "SGRSkeleton.h"

// Grey on black, as the Music app's own placeholders: the shapes a step lighter than the picture's place, so a
// row reads as a row over it. Both above 0.10: a grey at or under it is Spotify's base surface to the AMOLED hook
// (SGRAmoled.x, CAGradientLayer -setColors:), which would paint the picture's place black.
static const CGFloat kShapeWhite = 0.17, kPictureWhite = 0.11;
static const CGFloat kPictureFade = 96;   // the picture's bottom stretch that fades into the field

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
    shape.backgroundColor = [UIColor colorWithWhite:kShapeWhite alpha:1].CGColor;
    [self.layer addSublayer:shape];
    _drawn = YES;
}

@end
