#import "TKInjector.h"
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <unistd.h>

typedef uint32_t (*fn_SLSMainConnectionID)(void);
typedef int (*fn_SLSKeyEventUpdateCharacterTranslation)(CGEventRef);
typedef CFTypeRef (*fn_IOHIDEventSystemClientCreate)(CFAllocatorRef);
typedef CFTypeRef (*fn_IOHIDEventCreateKeyboardEvent)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, Boolean, uint32_t);
typedef void (*fn_IOHIDEventSystemClientDispatchEvent)(CFTypeRef, CFTypeRef);

static fn_SLSMainConnectionID pInjSLSMainConnectionID;
static fn_SLSKeyEventUpdateCharacterTranslation pInjSLSKeyEventUpdateCharTrans;
static fn_IOHIDEventSystemClientCreate pIOHIDEventSystemClientCreate;
static fn_IOHIDEventCreateKeyboardEvent pIOHIDEventCreateKeyboardEvent;
static fn_IOHIDEventSystemClientDispatchEvent pIOHIDEventSystemClientDispatchEvent;

static void init_injector_private_symbols(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (sl) {
            pInjSLSMainConnectionID        = (fn_SLSMainConnectionID)dlsym(sl, "SLSMainConnectionID");
            pInjSLSKeyEventUpdateCharTrans = (fn_SLSKeyEventUpdateCharacterTranslation)dlsym(sl, "SLSKeyEventUpdateCharacterTranslation");
        }
        void *iok = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (iok) {
            pIOHIDEventSystemClientCreate        = (fn_IOHIDEventSystemClientCreate)dlsym(iok, "IOHIDEventSystemClientCreate");
            pIOHIDEventCreateKeyboardEvent       = (fn_IOHIDEventCreateKeyboardEvent)dlsym(iok, "IOHIDEventCreateKeyboardEvent");
            pIOHIDEventSystemClientDispatchEvent = (fn_IOHIDEventSystemClientDispatchEvent)dlsym(iok, "IOHIDEventSystemClientDispatchEvent");
        }
    });
}

static CFTypeRef sharedHIDEventClient(void) {
    static CFTypeRef s_client = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        init_injector_private_symbols();
        if (pIOHIDEventSystemClientCreate) {
            s_client = pIOHIDEventSystemClientCreate(kCFAllocatorDefault);
        }
    });
    return s_client;
}

// Map macOS ANSI virtual keycode -> USB HID Usage Page 0x07 usage ID (for fallback IOHIDEvent dispatch
// ONLY if WindowServer CG connection is unavailable, preventing any double-typing when CGEventPost works).
static uint32_t macKeyCodeToUSBHIDUsage(CGKeyCode vk) {
    static const uint8_t map[128] = {
        [0]=0x04,  [1]=0x16,  [2]=0x07,  [3]=0x09,  [4]=0x0B,  [5]=0x0A,  [6]=0x1D,  [7]=0x1B,
        [8]=0x06,  [9]=0x19,  [11]=0x05, [12]=0x14, [13]=0x1A, [14]=0x08, [15]=0x15, [16]=0x1C,
        [17]=0x17, [18]=0x1E, [19]=0x1F, [20]=0x20, [21]=0x21, [22]=0x23, [23]=0x22, [24]=0x2E,
        [25]=0x26, [26]=0x24, [27]=0x2D, [28]=0x25, [29]=0x27, [30]=0x30, [31]=0x12, [32]=0x18,
        [33]=0x2F, [34]=0x0C, [35]=0x13, [36]=0x28, [37]=0x0F, [38]=0x0D, [39]=0x34, [40]=0x0E,
        [41]=0x33, [42]=0x31, [43]=0x36, [44]=0x38, [45]=0x11, [46]=0x10, [47]=0x37, [48]=0x2B,
        [49]=0x2C, [50]=0x35, [51]=0x2A, [53]=0x29, [55]=0xE3, [56]=0xE1, [58]=0xE2, [59]=0xE0,
        [123]=0x50,[124]=0x4F,[125]=0x51,[126]=0x52,
    };
    return (vk < 128) ? map[vk] : 0;
}

static BOOL shouldUseFallbackIOHIDDispatch(void) {
    init_injector_private_symbols();
    if (pInjSLSMainConnectionID && pInjSLSMainConnectionID() == 0) {
        return YES;
    }
    return NO;
}

static void dispatchFallbackIOHIDKey(CGKeyCode keyCode, Boolean down) {
    CFTypeRef client = sharedHIDEventClient();
    uint32_t usage = macKeyCodeToUSBHIDUsage(keyCode);
    if (!client || !usage || !pIOHIDEventCreateKeyboardEvent || !pIOHIDEventSystemClientDispatchEvent) {
        return;
    }
    CFTypeRef ev = pIOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, mach_absolute_time(),
                                                  0x07 /* kHIDPage_KeyboardOrKeypad */, usage, down, 0);
    if (ev) {
        pIOHIDEventSystemClientDispatchEvent(client, ev);
        CFRelease(ev);
    }
}

enum {
    kTKKeyA = 0,
    kTKKeyZ = 6,
    kTKKeyX = 7,
    kTKKeyC = 8,
    kTKKeyV = 9,
};

// Device-dependent left modifier masks expected by WindowServer symbolic hotkeys and Dock.
static const CGEventFlags kTKDevCtrlMask    = 0x00000001ULL;
static const CGEventFlags kTKDevShiftMask   = 0x00000002ULL;
static const CGEventFlags kTKDevCmdMask     = 0x00000008ULL;
static const CGEventFlags kTKDevAltMask     = 0x00000020ULL;
static const CGEventFlags kTKNonCoalesced   = 0x00000100ULL;

static const CGEventFlags kTKTrackedModMask =
    kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate |
    kCGEventFlagMaskControl | kCGEventFlagMaskShift;

static CGEventFlags g_heldModifiers = 0;

static CGEventSourceRef sharedEventSource(void) {
    static CGEventSourceRef s_src = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s_src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    });
    return s_src;
}

static CGEventFlags withDeviceModifierBits(CGEventFlags flags) {
    CGEventFlags out = flags & kTKTrackedModMask;
    if (out & kCGEventFlagMaskCommand)   out |= kTKDevCmdMask;
    if (out & kCGEventFlagMaskAlternate) out |= kTKDevAltMask;
    if (out & kCGEventFlagMaskControl)   out |= kTKDevCtrlMask;
    if (out & kCGEventFlagMaskShift)     out |= kTKDevShiftMask;
    out |= kTKNonCoalesced;
    return out;
}

static void postFlagsChanged(CGKeyCode modKeyCode, CGEventFlags newModFlags) {
    if (shouldUseFallbackIOHIDDispatch()) {
        Boolean isDown = false;
        if (modKeyCode == kTKKeyControl) isDown = (newModFlags & kCGEventFlagMaskControl) != 0;
        else if (modKeyCode == kTKKeyOption) isDown = (newModFlags & kCGEventFlagMaskAlternate) != 0;
        else if (modKeyCode == kTKKeyShift) isDown = (newModFlags & kCGEventFlagMaskShift) != 0;
        else if (modKeyCode == kTKKeyCommand) isDown = (newModFlags & kCGEventFlagMaskCommand) != 0;
        dispatchFallbackIOHIDKey(modKeyCode, isDown);
        return;
    }
    CGEventRef ev = CGEventCreateKeyboardEvent(sharedEventSource(), modKeyCode, false);
    if (!ev) return;
    CGEventSetType(ev, kCGEventFlagsChanged);
    CGEventSetIntegerValueField(ev, kCGEventSourceUserData, kTKInjectedEventMagic);
    CGEventSetFlags(ev, withDeviceModifierBits(newModFlags));
    CGEventPost(kCGHIDEventTap, ev);
    CFRelease(ev);
}

static void transitionModifiers(CGEventFlags fromFlags, CGEventFlags toFlags) {
    CGEventFlags cur = fromFlags & kTKTrackedModMask;
    CGEventFlags dst = toFlags & kTKTrackedModMask;
    if (cur == dst) return;

    struct ModEntry { CGEventFlags mask; CGKeyCode keyCode; };
    static const struct ModEntry mods[] = {
        { kCGEventFlagMaskControl,   kTKKeyControl },
        { kCGEventFlagMaskAlternate, kTKKeyOption  },
        { kCGEventFlagMaskShift,     kTKKeyShift   },
        { kCGEventFlagMaskCommand,   kTKKeyCommand },
    };

    // Assert newly pressed modifiers first, then release cleared modifiers in reverse order.
    for (size_t i = 0; i < sizeof(mods) / sizeof(mods[0]); i++) {
        if (!(cur & mods[i].mask) && (dst & mods[i].mask)) {
            cur |= mods[i].mask;
            postFlagsChanged(mods[i].keyCode, cur);
        }
    }
    for (size_t i = sizeof(mods) / sizeof(mods[0]); i > 0; i--) {
        size_t idx = i - 1;
        if ((cur & mods[idx].mask) && !(dst & mods[idx].mask)) {
            cur &= ~mods[idx].mask;
            postFlagsChanged(mods[idx].keyCode, cur);
        }
    }
}

// Map ASCII printable characters to standard US ANSI macOS virtual keycodes (+ shift needed).
static BOOL asciiToVirtualKey(unichar ch, CGKeyCode *outCode, BOOL *outShift) {
    struct Entry { unichar lo; unichar hi; CGKeyCode code; };
    static const struct Entry table[] = {
        {'a', 'A', 0},  {'s', 'S', 1},  {'d', 'D', 2},  {'f', 'F', 3},
        {'h', 'H', 4},  {'g', 'G', 5},  {'z', 'Z', 6},  {'x', 'X', 7},
        {'c', 'C', 8},  {'v', 'V', 9},  {'b', 'B', 11}, {'q', 'Q', 12},
        {'w', 'W', 13}, {'e', 'E', 14}, {'r', 'R', 15}, {'y', 'Y', 16},
        {'t', 'T', 17}, {'1', '!', 18}, {'2', '@', 19}, {'3', '#', 20},
        {'4', '$', 21}, {'6', '^', 22}, {'5', '%', 23}, {'=', '+', 24},
        {'9', '(', 25}, {'7', '&', 26}, {'-', '_', 27}, {'8', '*', 28},
        {'0', ')', 29}, {']', '}', 30}, {'o', 'O', 31}, {'u', 'U', 32},
        {'[', '{', 33}, {'i', 'I', 34}, {'p', 'P', 35}, {'l', 'L', 37},
        {'j', 'J', 38}, {'\'','"', 39}, {'k', 'K', 40}, {';', ':', 41},
        {'\\','|', 42}, {',', '<', 43}, {'/', '?', 44}, {'n', 'N', 45},
        {'m', 'M', 46}, {'.', '>', 47}, {'`', '~', 50},
    };
    for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++) {
        if (ch == table[i].lo) { *outCode = table[i].code; *outShift = NO;  return YES; }
        if (ch == table[i].hi) { *outCode = table[i].code; *outShift = YES; return YES; }
    }
    return NO;
}

@implementation TKInjector

+ (void)syncHeldModifiers:(CGEventFlags)heldFlags {
    CGEventFlags clean = heldFlags & kTKTrackedModMask;
    if (clean == g_heldModifiers) return;
    CGEventFlags prev = g_heldModifiers;
    g_heldModifiers = clean;
    transitionModifiers(prev, clean);
}

static void postKeyPair(CGKeyCode keyCode, CGEventFlags flags) {
    init_injector_private_symbols();
    CGEventFlags targetMods = (flags & kTKTrackedModMask) | g_heldModifiers;
    BOOL needTempTransition = (targetMods != g_heldModifiers);

    if (needTempTransition) {
        transitionModifiers(g_heldModifiers, targetMods);
        usleep(4000);
    }

    if (shouldUseFallbackIOHIDDispatch()) {
        dispatchFallbackIOHIDKey(keyCode, true);
        usleep(3000);
        dispatchFallbackIOHIDKey(keyCode, false);
    } else {
        CGEventFlags eventFlags = withDeviceModifierBits(targetMods);
        CGEventSourceRef src = sharedEventSource();
        CGEventRef down = CGEventCreateKeyboardEvent(src, keyCode, true);
        CGEventRef up   = CGEventCreateKeyboardEvent(src, keyCode, false);
        if (down && up) {
            CGEventSetIntegerValueField(down, kCGEventSourceUserData, kTKInjectedEventMagic);
            CGEventSetIntegerValueField(up, kCGEventSourceUserData, kTKInjectedEventMagic);
            CGEventSetFlags(down, eventFlags);
            CGEventSetFlags(up, eventFlags);
            // Re-translate SLSEventRecord character payload with exact Shift/modifier flags
            // (matching Apple's Assistive Control.app so loginwindow SecureEventInput receives
            // shifted uppercase & symbol password characters reliably).
            if (pInjSLSKeyEventUpdateCharTrans) {
                pInjSLSKeyEventUpdateCharTrans(down);
                pInjSLSKeyEventUpdateCharTrans(up);
            }
            CGEventPost(kCGHIDEventTap, down);
            usleep(3000);
            CGEventPost(kCGHIDEventTap, up);
        }
        if (down) CFRelease(down);
        if (up) CFRelease(up);
    }

    if (needTempTransition) {
        // Give WindowServer / Dock / loginwindow a brief window to observe held flags
        // on shortcuts (Cmd+Tab, Cmd+Opt+Esc, Cmd+Space) before releasing one-shot modifiers.
        usleep((keyCode == kTKKeyTab || keyCode == kTKKeyEscape) ? 20000 : 4000);
        transitionModifiers(targetMods, g_heldModifiers);
    }
}

static void postUnicodeChunk(CGKeyCode hintKeyCode, const UniChar *buf, UniCharCount len) {
    if (len == 0) return;
    // Use private source for plain Unicode character injection so stray Shift state never alters glyphs.
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);
    CGEventRef down = CGEventCreateKeyboardEvent(src, hintKeyCode, true);
    CGEventRef up   = CGEventCreateKeyboardEvent(src, hintKeyCode, false);
    if (down && up) {
        CGEventSetIntegerValueField(down, kCGEventSourceUserData, kTKInjectedEventMagic);
        CGEventSetIntegerValueField(up, kCGEventSourceUserData, kTKInjectedEventMagic);
        CGEventSetFlags(down, 0);
        CGEventSetFlags(up, 0);
        CGEventKeyboardSetUnicodeString(down, len, buf);
        CGEventKeyboardSetUnicodeString(up, len, buf);
        CGEventPost(kCGHIDEventTap, down);
        CGEventPost(kCGHIDEventTap, up);
    }
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    if (src) CFRelease(src);
}

+ (void)sendVirtualKey:(CGKeyCode)keyCode flags:(CGEventFlags)flags {
    postKeyPair(keyCode, flags);
}

+ (void)sendEscapeWithModifiers:(CGEventFlags)modifiers {
    postKeyPair(kTKKeyEscape, modifiers);
}

+ (void)deleteBackwardCount:(NSUInteger)count modifiers:(CGEventFlags)modifiers {
    for (NSUInteger i = 0; i < count; i++) {
        postKeyPair(kTKKeyDelete, modifiers);
        if (count > 1) usleep(2500);
    }
}

+ (void)deleteBackwardCount:(NSUInteger)count {
    [self deleteBackwardCount:count modifiers:0];
}

+ (void)insertText:(NSString *)text {
    [self insertText:text modifiers:0 preferVirtualKeycodes:NO];
}

+ (void)insertText:(NSString *)text modifiers:(CGEventFlags)modifiers preferVirtualKeycodes:(BOOL)preferVK {
    if (!text.length) return;

    if (text.length == 1) {
        unichar ch = [text characterAtIndex:0];
        if (ch == 0x2019 || ch == 0x2018) ch = '\'';
        if (ch == 0x201C || ch == 0x201D) ch = '"';

        if (ch == '\n' || ch == '\r') { postKeyPair(kTKKeyReturn, modifiers); return; }
        if (ch == '\t')               { postKeyPair(kTKKeyTab,    modifiers); return; }
        if (ch == ' ')                { postKeyPair(kTKKeySpace,  modifiers); return; }
        if (ch == 0x1b)               { postKeyPair(kTKKeyEscape, modifiers); return; }
        if (ch == 0x7f || ch == 0x08) { postKeyPair(kTKKeyDelete, modifiers); return; }

        CGKeyCode vk = 0;
        BOOL needShift = NO;
        BOOL mapped = asciiToVirtualKey(ch, &vk, &needShift);
        if (mapped && (modifiers != 0 || preferVK)) {
            CGEventFlags f = modifiers;
            if (needShift) f |= kCGEventFlagMaskShift;
            postKeyPair(vk, f);
            return;
        }
        if (mapped && modifiers == 0) {
            UniChar u = (UniChar)ch;
            postUnicodeChunk(vk, &u, 1);
            return;
        }
    }

    // Stream UTF-16 code units (Emoji, accented characters, CJK, Cyrillic, Arabic, Hangul, predictions)
    NSUInteger len = text.length;
    NSUInteger i = 0;
    while (i < len) {
        unichar ch = [text characterAtIndex:i];
        if (ch == '\n' || ch == '\r') { postKeyPair(kTKKeyReturn, modifiers); i++; continue; }
        if (ch == '\t')               { postKeyPair(kTKKeyTab,    modifiers); i++; continue; }
        if (ch == 0x1b)               { postKeyPair(kTKKeyEscape, modifiers); i++; continue; }
        UniChar chunk[20];
        UniCharCount clen = 0;
        while (i < len && clen < 16) {
            unichar c = [text characterAtIndex:i];
            if (c == '\n' || c == '\r' || c == '\t' || c == 0x1b) break;
            chunk[clen++] = c;
            i++;
            if (c >= 0xD800 && c <= 0xDBFF && i < len) {
                chunk[clen++] = [text characterAtIndex:i++];
            }
        }
        postUnicodeChunk(0, chunk, clen);
        if (i < len) usleep(2500);
    }
}

+ (void)sendUndo  { postKeyPair(kTKKeyZ, kCGEventFlagMaskCommand); }
+ (void)sendRedo  { postKeyPair(kTKKeyZ, kCGEventFlagMaskCommand | kCGEventFlagMaskShift); }
+ (void)sendPaste { postKeyPair(kTKKeyV, kCGEventFlagMaskCommand); }
+ (void)sendCopy  { postKeyPair(kTKKeyC, kCGEventFlagMaskCommand); }
+ (void)sendCut   { postKeyPair(kTKKeyX, kCGEventFlagMaskCommand); }

@end
