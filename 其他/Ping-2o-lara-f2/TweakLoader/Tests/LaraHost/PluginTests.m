// Exercise the same three libraries as the app without a SpringBoard session.
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import "../../../tweaks/TweakABI.h"
#import <assert.h>
#import <math.h>

static void testSnow(void) {
    LaraSnow snow = LaraSnowEffect(85, 1, 0xFF8000);
    NSData *png = [[NSData alloc] initWithBase64EncodedString:@(snow.flakePNGBase64) options:0];
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)png, NULL);
    assert(source);
    CGImageRef sprite = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    assert(sprite && CGImageGetWidth(sprite) == 48 && CGImageGetHeight(sprite) == 48);
    assert(snow.red == 1 && snow.green == 128.0 / 255 && snow.blue == 0);
    assert(snow.birthRate == 2 && snow.lifetime == 13 && snow.velocity == 35);
    LaraSnow fast = LaraSnowEffect(170, 2, 0);
    assert(fast.velocity == snow.velocity * 2 && fast.acceleration == snow.acceleration * 4);
    assert(fast.birthRate * fast.lifetime == snow.birthRate * snow.lifetime * 2);
    CAEmitterCell *cell = [CAEmitterCell emitterCell];
    cell.contents = (__bridge id)sprite;
    cell.birthRate = snow.birthRate;
    cell.lifetime = snow.lifetime;
    CAEmitterLayer *emitter = [CAEmitterLayer layer];
    emitter.emitterCells = @[cell];
    assert(emitter.emitterCells.count == 1 && emitter.emitterCells.firstObject.contents);
    CGImageRelease(sprite);
    CFRelease(source);
}

static void testIcons(void) {
    LaraIconBounce first = LaraIconBounceEffect(17, 0), second = LaraIconBounceEffect(24, 1);
    assert(fabs(first.bounce.to + 2.4) < 1e-6 && second.bounce.to < first.bounce.to);
    assert(first.wiggle.from == -first.wiggle.to && first.bounce.offset != second.bounce.offset);
    assert(first.bounce.offset < first.bounce.duration);
    CATransform3D left = LaraCylinderEffect(90, false, -0.75);
    CATransform3D right = LaraCylinderEffect(90, false, 0.75);
    assert(left.m13 == -right.m13 && left.m43 == right.m43 && right.m43 < 0);
    assert(CATransform3DEqualToTransform(left, LaraCylinderEffect(90, true, 0.75)));
    assert(fabs(right.m13) < fabs(LaraCylinderEffect(180, false, 0.75).m13));
    assert(LaraCylinderEffect(90, false, 0).m43 == 0);

    CALayer *layer = [CALayer layer];
    CATransform3D scale = CATransform3DMakeScale(1.2, 1.2, 1);
    layer.transform = scale;
    CABasicAnimation *bend = [CABasicAnimation animationWithKeyPath:@"transform"];
    bend.fromValue = bend.toValue = [NSValue valueWithCATransform3D:left];
    bend.duration = 1;
    bend.additive = YES;
    bend.repeatCount = HUGE_VALF;
    [layer addAnimation:bend forKey:@"laraCylinder"];
    [layer addAnimation:bend forKey:@"laraCylinder"];
    assert(layer.animationKeys.count == 1);
    [layer removeAnimationForKey:@"laraCylinder"];
    assert(!layer.animationKeys.count && CATransform3DEqualToTransform(layer.transform, scale));
}

int main(void) {
    @autoreleasepool {
        testSnow();
        testIcons();
        puts("Lara visual plugin checks passed");
    }
    return 0;
}
