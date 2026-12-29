// Rendering for the three linked effects. The libraries only calculate visual
// parameters. Keep Home view access inside Lara's existing Home worker.
#import "TweakLoader.h"
#import "../../tweaks/TweakABI.h"
#import "cyanide_home/CHome.h"
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>

static uint64_t iconManager(void) {
    uint64_t controller = r_msg2_main(r_class("SBIconController"), "sharedInstance", 0, 0, 0, 0);
    return r_msg2_main(controller, "iconManager", 0, 0, 0, 0);
}

static uint64_t rootFolder(uint64_t manager) {
    if (r_responds(manager, "rootFolderController"))
        return r_msg2_main(manager, "rootFolderController", 0, 0, 0, 0);
    if (r_responds(manager, "_rootFolderController"))
        return r_msg2_main(manager, "_rootFolderController", 0, 0, 0, 0);
    return 0;
}

// CH declares even unused argument slots nonnull. Use a zero-length
// placeholder for those slots.
static const uint64_t unused = 0;
#define NO_ARG &unused, 0

// Use the Home helpers' typed property path for Core Animation's mixed
// float, CGFloat and struct setters. Stop at the first unconfirmed setter.
#define SET_CA(object, property, value) do { \
    __auto_type propertyValue = (value); \
    r_msg2_main_raw(object, "set" #property ":", &propertyValue, sizeof(propertyValue), \
                    NO_ARG, NO_ARG, NO_ARG); \
    if (!r_last_main_ok()) return false; \
} while (0)

static bool configureSnow(uint64_t emitter, uint64_t cell, uint64_t image, uint64_t color,
                          uint64_t shape, uint64_t cells, uint64_t name, CGRect bounds, LaraSnow snow) {
    uint64_t sprite = r_msg2_main(image, "CGImage", 0, 0, 0, 0);
    uint64_t tint = r_msg2_main(color, "CGColor", 0, 0, 0, 0);
    if (!sprite || !tint) return false;
    SET_CA(cell, Contents, sprite);
    SET_CA(cell, Color, tint);
    SET_CA(cell, ContentsScale, 2.0);
    SET_CA(cell, BirthRate, snow.birthRate);
    SET_CA(cell, Lifetime, snow.lifetime);
    SET_CA(cell, LifetimeRange, snow.lifetimeRange);
    SET_CA(cell, Velocity, snow.velocity);
    SET_CA(cell, VelocityRange, snow.velocityRange);
    SET_CA(cell, EmissionLongitude, M_PI_2);
    SET_CA(cell, EmissionRange, M_PI);
    SET_CA(cell, YAcceleration, snow.acceleration);
    SET_CA(cell, Scale, 0.38);
    SET_CA(cell, ScaleRange, 0.22);
    SET_CA(cell, SpinRange, snow.spinRange);
    SET_CA(cell, AlphaSpeed, snow.alphaSpeed);
    SET_CA(emitter, Name, name);
    SET_CA(emitter, Frame, bounds);
    SET_CA(emitter, ZPosition, 1000000.0);
    SET_CA(emitter, EmitterShape, shape);
    SET_CA(emitter, EmitterPosition, CGPointMake(bounds.size.width / 2, -20));
    SET_CA(emitter, EmitterSize, CGSizeMake(bounds.size.width * 0.9, 0));
    SET_CA(emitter, EmitterCells, cells);
    return true;
}

static bool addSnow(uint64_t layer, uint64_t name, LaraSnow snow) {
    CGRect bounds;
    if (!r_msg2_main_struct_ret(layer, "bounds", &bounds, sizeof(bounds), NO_ARG, NO_ARG, NO_ARG, NO_ARG)
        || CGRectIsEmpty(bounds)) return false;

    uint64_t encoded = r_cfstr(snow.flakePNGBase64);
    if (!encoded) return false;
    uint64_t data = r_msg2_main(r_class("NSData"), "alloc", 0, 0, 0, 0);
    data = r_msg2_main(data, "initWithBase64EncodedString:options:", encoded, 0, 0, 0);
    r_release(encoded);
    if (!data) return false;
    uint64_t image = r_msg2_main(r_class("UIImage"), "alloc", 0, 0, 0, 0);
    image = r_msg2_main(image, "initWithData:", data, 0, 0, 0);
    r_release(data);
    if (!image) return false;

    double alpha = 1;
    uint64_t color = r_msg2_main(r_class("UIColor"), "alloc", 0, 0, 0, 0);
    color = r_msg2_main_raw(color, "initWithRed:green:blue:alpha:",
                            &snow.red, sizeof(double), &snow.green, sizeof(double),
                            &snow.blue, sizeof(double), &alpha, sizeof(double));
    uint64_t emitter = r_msg2_main(r_class("CAEmitterLayer"), "new", 0, 0, 0, 0);
    uint64_t cell = r_msg2_main(r_class("CAEmitterCell"), "new", 0, 0, 0, 0);
    uint64_t shape = r_cfstr("line");
    uint64_t cells = r_msg2_main(r_class("NSMutableArray"), "new", 0, 0, 0, 0);
    if (cell && cells) r_msg2_main(cells, "addObject:", cell, 0, 0, 0);
    bool ok = emitter && cell && cells && r_last_main_ok() && shape && color &&
        configureSnow(emitter, cell, image, color, shape, cells, name, bounds, snow);
    if (ok) {
        r_msg2_main(layer, "addSublayer:", emitter, 0, 0, 0);
        ok = r_last_main_ok();
    }
    r_release(cells);
    r_release(shape);
    r_release(cell);
    r_release(emitter);
    r_release(color);
    r_release(image);
    return ok;
}

static bool removeSnow(uint64_t layer, uint64_t name) {
    uint64_t layers = r_msg2_main_retained(layer, "sublayers");
    if (!layers) return r_last_main_ok();
    uint64_t emitters[32];
    uint64_t cls = r_class("CAEmitterLayer");
    int n = cls ? r_array_items_of_class(layers, cls, emitters, 32) : -1;
    bool ok = n >= 0 && n < 32;
    for (int i = 0; ok && i < n; ++i) {
        uint64_t existing = r_msg2_main(emitters[i], "name", 0, 0, 0, 0);
        ok = r_last_main_ok();
        if (!ok || !existing) continue;
        bool ours = r_msg2_main(name, "isEqualToString:", existing, 0, 0, 0) != 0;
        ok = r_last_main_ok();
        if (ok && ours) {
            r_msg2_main(emitters[i], "removeFromSuperlayer", 0, 0, 0, 0);
            ok = r_last_main_ok();
        }
    }
    r_release(layers);
    return ok;
}

bool lara_snow(bool enabled, double flakes, double speed, uint32_t rgb) {
    if (enabled && (!(flakes >= 10 && flakes <= 200) || !(speed >= 0.25 && speed <= 3))) return false;
    // A foreground app can make keyWindow refer to a system overlay.
    uint64_t root = rootFolder(iconManager());
    uint64_t view = r_msg2_main(root, "view", 0, 0, 0, 0);
    uint64_t window = r_msg2_main(view, "window", 0, 0, 0, 0);
    uint64_t layer = r_msg2_main_retained(window, "layer");
    uint64_t name = r_cfstr("laraSnowLayer");
    bool ok = layer && name && removeSnow(layer, name);
    if (ok && enabled) ok = addSnow(layer, name, LaraSnowEffect(flakes, speed, rgb));
    r_release(name);
    r_release(layer);
    return ok;
}

// Keep snapshots alive only for the visit. Never keep view addresses between
// edits, across SpringBoard targets or after a layout change.
typedef bool (^IconVisitor)(uint64_t layer, unsigned index, double x);

static bool visitIcons(bool includeDock, bool needPosition, IconVisitor visit) {
    uint64_t manager = iconManager();
    uint64_t root = rootFolder(manager);
    uint64_t folder = 0;
    if (r_responds(root, "folderView"))
        folder = r_msg2_main(root, "folderView", 0, 0, 0, 0);
    if (!folder && r_responds(root, "rootFolderView"))
        folder = r_msg2_main(root, "rootFolderView", 0, 0, 0, 0);
    if (!folder && r_responds(root, "contentView"))
        folder = r_msg2_main(root, "contentView", 0, 0, 0, 0);
    if (!r_responds(folder, "iconListViews")) return false;
    uint64_t lists = r_msg2_main_retained(folder, "iconListViews");
    if (!lists) return false;
    uint64_t pages[66];
    uint64_t listClass = r_class("SBIconListView"), iconClass = r_class("SBIconView");
    int count = listClass ? r_array_items_of_class(lists, listClass, pages, 65) : 0;
    bool ok = iconClass && count > 0 && count <= 64;
    uint64_t dock = 0;
    if (ok && r_responds(manager, "dockListView"))
        dock = r_msg2_main_retained(manager, "dockListView");
    if (dock && includeDock) pages[count++] = dock;

    unsigned visited = 0;
    for (int i = 0; ok && i < count; ++i) {
        if (pages[i] == dock && (!includeDock || i != count - 1)) continue;
        uint64_t subs = r_msg2_main_retained(pages[i], "subviews");
        if (!subs) { ok = false; break; }
        uint64_t icons[257];
        int n = r_array_items_of_class(subs, iconClass, icons, 257);
        ok = n >= 0 && n <= 256;
        CGRect bounds = CGRectZero;
        if (ok && n && needPosition)
            ok = r_msg2_main_struct_ret(pages[i], "bounds", &bounds, sizeof(bounds),
                                        NO_ARG, NO_ARG, NO_ARG, NO_ARG) && bounds.size.width > 0;
        for (int j = 0; ok && j < n; ++j) {
            double x = 0;
            if (needPosition) {
                CGPoint center;
                ok = r_msg2_main_struct_ret(icons[j], "center", &center, sizeof(center),
                                             NO_ARG, NO_ARG, NO_ARG, NO_ARG);
                if (!ok) break;
                x = (center.x - CGRectGetMidX(bounds)) * 2 / bounds.size.width;
            }
            uint64_t layer = r_msg2_main(icons[j], "layer", 0, 0, 0, 0);
            ok = layer && visit(layer, visited, x);
            if (ok) ++visited;
        }
        r_release(subs);
    }
    r_release(dock);
    r_release(lists);
    ch_logf("[Tweak Loader] Updated %u icons%s\n", visited, ok ? "" : " (partial)");
    return ok && visited > 0;
}

static bool changeAnimation(uint64_t layer, uint64_t key, uint64_t animation) {
    if (animation) r_msg2_main(layer, "addAnimation:forKey:", animation, key, 0, 0);
    else r_msg2_main(layer, "removeAnimationForKey:", key, 0, 0, 0);
    return r_last_main_ok();
}

static bool configureAnimation(uint64_t animation, uint64_t path, uint64_t from, uint64_t to,
                               double duration, double offset, bool oscillate) {
    SET_CA(animation, KeyPath, path);
    SET_CA(animation, FromValue, from);
    SET_CA(animation, ToValue, to);
    SET_CA(animation, Additive, (BOOL)YES);
    SET_CA(animation, Duration, duration);
    SET_CA(animation, RepeatCount, HUGE_VALF);
    if (oscillate) {
        SET_CA(animation, Autoreverses, (BOOL)YES);
        SET_CA(animation, TimeOffset, offset);
        uint64_t ease = r_cfstr("easeInEaseOut");
        if (!ease) return false;
        uint64_t timing = r_msg2_main(r_class("CAMediaTimingFunction"), "functionWithName:", ease, 0, 0, 0);
        r_release(ease);
        if (!timing) return false;
        SET_CA(animation, TimingFunction, timing);
    }
    return true;
}

static uint64_t oscillation(uint64_t path, LaraOscillation motion) {
    uint64_t numbers = r_class("NSNumber");
    uint64_t from = r_msg2_main(numbers, "alloc", 0, 0, 0, 0);
    from = r_msg2_main_raw(from, "initWithDouble:", &motion.from, sizeof(double),
                            NO_ARG, NO_ARG, NO_ARG);
    uint64_t to = r_msg2_main(numbers, "alloc", 0, 0, 0, 0);
    to = r_msg2_main_raw(to, "initWithDouble:", &motion.to, sizeof(double),
                          NO_ARG, NO_ARG, NO_ARG);
    uint64_t animation = r_msg2_main(r_class("CABasicAnimation"), "new", 0, 0, 0, 0);
    bool ok = from && to && animation &&
        configureAnimation(animation, path, from, to, motion.duration, motion.offset, true);
    r_release(from);
    r_release(to);
    if (!ok) r_release(animation);
    return ok ? animation : 0;
}

bool lara_icon_bounce(bool enabled, double lift) {
    if (enabled && !(lift >= 5 && lift <= 24)) return false;
    uint64_t bounce = r_cfstr("laraIconBounce"), wiggle = r_cfstr("laraIconWiggle");
    uint64_t y = enabled ? r_cfstr("transform.translation.y") : 0;
    uint64_t z = enabled ? r_cfstr("transform.rotation.z") : 0;
    // CALayer copies animations. Reuse a staggered sequence across pages.
    enum { phases = 8 };
    uint64_t animations[phases][2] = {0};
    uint64_t (*pairs)[2] = animations;
    bool ok = bounce && wiggle && (!enabled || (y && z)) &&
        visitIcons(true, false, ^bool(uint64_t layer, unsigned index, double x) {
            unsigned slot = index % phases;
            uint64_t *pair = pairs[slot];
            if (enabled && !pair[0]) {
                LaraIconBounce effect = LaraIconBounceEffect(lift, slot);
                pair[0] = oscillation(y, effect.bounce);
                pair[1] = oscillation(z, effect.wiggle);
                if (!pair[0] || !pair[1]) return false;
            }
            return changeAnimation(layer, bounce, pair[0]) && changeAnimation(layer, wiggle, pair[1]);
        });
    for (int i = 0; i < phases; ++i) {
        r_release(animations[i][0]);
        r_release(animations[i][1]);
    }
    r_release(y);
    r_release(z);
    r_release(bounce);
    r_release(wiggle);
    return ok;
}

bool lara_cylinder(bool enabled, double rotation, bool reverse) {
    if (enabled && !(rotation >= 30 && rotation <= 180)) return false;
    uint64_t key = r_cfstr("laraCylinder");
    uint64_t path = enabled ? r_cfstr("transform") : 0;
    // CALayer copies the animation. Build one per column for this visit.
    // A constant, additive animation leaves the model transform used by
    // Home scale intact. Removing just our key flattens the column.
    NSMutableDictionary<NSNumber *, NSNumber *> *columns = [NSMutableDictionary dictionary];
    bool ok = key && (!enabled || path) &&
        visitIcons(false, enabled, ^bool(uint64_t layer, unsigned index, double x) {
            if (!enabled) return changeAnimation(layer, key, 0);
            uint64_t animation = columns[@(x)].unsignedLongLongValue;
            if (!animation) {
                animation = r_msg2_main(r_class("CABasicAnimation"), "new", 0, 0, 0, 0);
                if (!animation) return false;
                columns[@(x)] = @(animation);
                CATransform3D matrix = LaraCylinderEffect(rotation, reverse, x);
                uint64_t value = r_msg2_main_raw(r_class("NSValue"), "valueWithCATransform3D:",
                                                  &matrix, sizeof(matrix), NO_ARG, NO_ARG, NO_ARG);
                if (!value || !configureAnimation(animation, path, value, value, 1, 0, false)) return false;
            }
            return changeAnimation(layer, key, animation);
        });
    for (NSNumber *animation in columns.allValues) r_release(animation.unsignedLongLongValue);
    r_release(path);
    r_release(key);
    return ok;
}
