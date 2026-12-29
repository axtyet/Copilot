// Bundled visual effects. The three libraries are linked by name, so a recipe
// cannot supply a binary, a selector or a target. All values are in points,
// seconds and radians. The app owns the views and all apply/remove operations.
#pragma once

#include <QuartzCore/CATransform3D.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    const char *flakePNGBase64;
    float birthRate, lifetime, lifetimeRange, alphaSpeed;
    double velocity, velocityRange, acceleration, spinRange;
    double red, green, blue;
} LaraSnow;

typedef struct {
    double from, to, duration, offset;
} LaraOscillation;

typedef struct {
    LaraOscillation bounce, wiggle;
} LaraIconBounce;

LaraSnow LaraSnowEffect(double flakes, double speed, uint32_t rgb);
LaraIconBounce LaraIconBounceEffect(double lift, unsigned index);
// x is the icon center relative to the page center, in half-page widths.
CATransform3D LaraCylinderEffect(double rotation, bool reverse, double x);
