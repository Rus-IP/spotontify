#ifndef MOCK_QUARTZCORE_H
#define MOCK_QUARTZCORE_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct CATransform3D {
    CGFloat m11, m12, m13, m14;
    CGFloat m21, m22, m23, m24;
    CGFloat m31, m32, m33, m34;
    CGFloat m41, m42, m43, m44;
} CATransform3D;

extern const CATransform3D CATransform3DIdentity;

static inline BOOL CATransform3DIsIdentity(CATransform3D t) {
    return t.m11 == 1 && t.m12 == 0 && t.m13 == 0 && t.m14 == 0 &&
           t.m21 == 0 && t.m22 == 1 && t.m23 == 0 && t.m24 == 0 &&
           t.m31 == 0 && t.m32 == 0 && t.m33 == 1 && t.m34 == 0 &&
           t.m41 == 0 && t.m42 == 0 && t.m43 == 0 && t.m44 == 1;
}

typedef NSString *CALayerCornerCurve;
extern CALayerCornerCurve const kCACornerCurveContinuous;
extern CALayerCornerCurve const kCACornerCurveCircular;

#define CALayer SGRMockCALayer
#define CATransaction SGRMockCATransaction

@interface CALayer : NSObject
@property (nonatomic) CGRect bounds;
@property (nonatomic) CGRect frame;
@property (nonatomic) CGPoint position;
@property (nonatomic) CGPoint anchorPoint;
@property (nonatomic) CGFloat cornerRadius;
@property (nonatomic, copy, nullable) CALayerCornerCurve cornerCurve;
@property (nonatomic, nullable) CGColorRef backgroundColor;
@property (nonatomic, nullable) CGColorRef borderColor;
@property (nonatomic) CGFloat borderWidth;
@property (nonatomic, nullable) CGColorRef shadowColor;
@property (nonatomic) float shadowOpacity;
@property (nonatomic) CGFloat shadowRadius;
@property (nonatomic) CGSize shadowOffset;
@property (nonatomic, nullable) CGPathRef shadowPath;
@property (nonatomic) CATransform3D sublayerTransform;
@property (nonatomic, strong, nullable) CALayer *mask;
@property (nonatomic) float opacity;
@property (nonatomic) CGFloat zPosition;
@property (nonatomic, readonly, copy) NSArray<CALayer *> *sublayers;
- (void)addSublayer:(CALayer *)layer;
- (void)removeAllAnimations;
@end

@interface CATransaction : NSObject
+ (void)begin;
+ (void)commit;
+ (void)setDisableActions:(BOOL)flag;
@end

NS_ASSUME_NONNULL_END

#endif
