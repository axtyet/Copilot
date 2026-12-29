#import "../TweakABI.h"
#include <math.h>

LaraIconBounce LaraIconBounceEffect(double lift, unsigned index) {
    // Keep the continuous motion gentler than the preview's one-shot tap.
    double phase = fmod(index * 0.137 + 0.11, 1);
    double bounce = 0.62 + 0.28 * phase;
    double wiggle = 0.38 + 0.20 * phase;
    return (LaraIconBounce){
        .bounce = {0, -2.4 * lift / 17, bounce, phase * bounce},
        .wiggle = {-0.018, 0.018, wiggle, phase * wiggle}
    };
}
