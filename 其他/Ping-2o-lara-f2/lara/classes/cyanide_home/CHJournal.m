//
//  CHJournal.m
//  lara-f2 — Cyanide Home/SpringBoard port
//
//  Undo journal + shared SpringBoard ivar helpers, adapted from Cyanide's
//  SpringBoard tweaks source (AGPL-3.0, kolbicz/Cyanide).
//

#import "CHome.h"
#import "CHInternal.h"
#import <Foundation/Foundation.h>
#import <stdio.h>
#import <string.h>
#import <unistd.h>
#import <errno.h>
#import <signal.h>
#import <stdlib.h>
#import <sys/sysctl.h>
#import <sys/time.h>
int ch_ios_major_version(void)
{
    return (int)[[NSProcessInfo processInfo] operatingSystemVersion].majorVersion;
}

#pragma mark - Undo journal

// Stored in Cyanide's defaults as
//   { pid, boot, tweaks: { name: [ { t, a, o, p, n, obj, cls } ] } }
// t: "w" memory write (n bytes at a), "m" method swap (a = Method), "x" a
// marker for a tweak undone by code rather than by values (double-tap).
// o: the value before any tweak changed it, p: the value the tweak wrote.
// Numbers are hex strings: signed IMPs don't fit a plist integer.
static NSString *const kCHJournalKey = @"LaraCHUndo";
static NSString *const kCHTweakNames[CHTweakCount] = {
    @"applib", @"flyin", @"dots", @"wake", @"backlight", @"doubletap", @"drag",
};
static int g_ds_journal_tweak = -1;

static uint64_t ch_boot_time(void)
{
    struct timeval bootTime = {0};
    size_t size = sizeof(bootTime);
    if (sysctlbyname("kern.boottime", &bootTime, &size, NULL, 0) != 0) return 0;
    return (uint64_t)bootTime.tv_sec;
}

static NSString *ch_hex(uint64_t value)
{
    return [NSString stringWithFormat:@"%llx", value];
}

static uint64_t ch_unhex(id value)
{
    return [value isKindOfClass:NSString.class] ? strtoull([value UTF8String], NULL, 16) : 0;
}

static NSMutableDictionary *ch_journal_load(void)
{
    NSDictionary *raw = [NSUserDefaults.standardUserDefaults dictionaryForKey:kCHJournalKey];
    if (!raw) return nil;
    NSMutableDictionary *tweaks = [NSMutableDictionary dictionary];
    NSDictionary *rawTweaks = [raw[@"tweaks"] isKindOfClass:NSDictionary.class] ? raw[@"tweaks"] : @{};
    for (NSString *name in rawTweaks) {
        NSArray *entries = rawTweaks[name];
        if ([entries isKindOfClass:NSArray.class] && entries.count) tweaks[name] = [entries mutableCopy];
    }
    return [@{ @"pid": raw[@"pid"] ?: @0, @"boot": raw[@"boot"] ?: @0, @"tweaks": tweaks } mutableCopy];
}

static void ch_journal_save(NSDictionary *journal)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([journal[@"tweaks"] count] == 0) [d removeObjectForKey:kCHJournalKey];
    else [d setObject:journal forKey:kCHJournalKey];
}

static bool ch_journal_is_for(NSDictionary *journal, int pid)
{
    return journal && pid > 0 && [journal[@"pid"] intValue] == pid &&
           [journal[@"boot"] unsignedLongLongValue] == ch_boot_time();
}

// The journal of the open session's SpringBoard; a journal of an earlier
// SpringBoard is dropped, its patches died with it.
static NSMutableDictionary *ch_journal_for_session(void)
{
    int pid = remote_call_current_pid();
    NSMutableDictionary *journal = ch_journal_load();
    if (!ch_journal_is_for(journal, pid)) {
        journal = [@{ @"pid": @(pid), @"boot": @(ch_boot_time()),
                      @"tweaks": [NSMutableDictionary dictionary] } mutableCopy];
    }
    return journal;
}

void ch_journal_record(NSString *type, uint64_t addr, uint64_t orig, uint64_t patched,
                              int size, uint64_t obj, uint64_t cls)
{
    if (g_ds_journal_tweak < 0 || g_ds_journal_tweak >= CHTweakCount || !addr) return;
    if (remote_call_current_pid() <= 0) return;
    @synchronized (kCHJournalKey) {
        NSMutableDictionary *journal = ch_journal_for_session();
        NSMutableDictionary *tweaks = journal[@"tweaks"];
        NSString *me = kCHTweakNames[g_ds_journal_tweak];
        NSString *a = ch_hex(addr);
        // Already changed by this or another tweak: what it held before that
        // is the value to put back.
        BOOL known = NO;
        for (NSString *name in tweaks) {
            for (NSDictionary *e in tweaks[name]) {
                if ([e[@"t"] isEqual:type] && [e[@"a"] isEqual:a]) {
                    orig = ch_unhex(e[@"o"]);
                    known = YES;
                    break;
                }
            }
            if (known) break;
        }
        NSMutableArray *mine = tweaks[me] ?: [NSMutableArray array];
        NSDictionary *entry = @{ @"t": type, @"a": a, @"o": ch_hex(orig), @"p": ch_hex(patched),
                                 @"n": @(size), @"obj": ch_hex(obj), @"cls": ch_hex(cls) };
        NSUInteger index = [mine indexOfObjectPassingTest:^BOOL(NSDictionary *e, NSUInteger i, BOOL *stop) {
            return [e[@"t"] isEqual:type] && [e[@"a"] isEqual:a];
        }];
        if (index != NSNotFound) mine[index] = entry;
        else [mine addObject:entry];
        tweaks[me] = mine;
        ch_journal_save(journal);
    }
}

void ch_journal_begin(CHTweak tweak)
{
    g_ds_journal_tweak = (tweak >= 0 && tweak < CHTweakCount) ? (int)tweak : -1;
}

void ch_journal_write(uint64_t addr, const void *newValue, int size,
                             uint64_t obj, uint64_t cls)
{
    if (!addr || !newValue || (size != 1 && size != 4 && size != 8)) return;
    uint64_t orig = 0, patched = 0;
    if (!ch_remote_read(addr, &orig, (uint64_t)size)) return;
    memcpy(&patched, newValue, (size_t)size);
    ch_journal_record(@"w", addr, orig, patched, size, obj, cls);
}

void ch_journal_method(uint64_t method, uint64_t origImp, uint64_t patchedImp)
{
    ch_journal_record(@"m", method, origImp, patchedImp, 8, 0, 0);
}

bool ch_tweak_undo_pending(CHTweak tweak)
{
    if (tweak < 0 || tweak >= CHTweakCount) return false;
    @synchronized (kCHJournalKey) {
        NSMutableDictionary *journal = ch_journal_load();
        if (!journal) return false;
        int pid = [journal[@"pid"] intValue];
        int current = remote_call_current_pid();
        // Without a session: a SpringBoard that has exited (respring) or a
        // previous boot means its patches are gone.
        bool alive = [journal[@"boot"] unsignedLongLongValue] == ch_boot_time() && pid > 0 &&
                     (current > 0 ? current == pid : !(kill(pid, 0) != 0 && errno == ESRCH));
        if (!alive) {
            [NSUserDefaults.standardUserDefaults removeObjectForKey:kCHJournalKey];
            return false;
        }
        return [journal[@"tweaks"][kCHTweakNames[tweak]] count] > 0;
    }
}


uint64_t ch_try_msg0(uint64_t obj, const char *selName)
{
    if (!r_is_objc_ptr(obj) || !r_responds(obj, selName)) return 0;
    return r_msg2(obj, selName, 0, 0, 0, 0);
}

uint64_t ch_object_class(uint64_t obj)
{
    if (!r_is_objc_ptr(obj)) return 0;
    uint64_t cls = r_dlsym_call(R_TIMEOUT, "object_getClass", obj, 0, 0, 0, 0, 0, 0, 0);
    if (r_is_objc_ptr(cls)) return cls;
    return ch_try_msg0(obj, "class");
}

// Diagnostics only. Knowing which concrete classes SpringBoard hands back is
// the difference between fixing the iOS 17 path and guessing at it.
void ch_read_class_name(uint64_t obj, char *out, size_t outLen)
{
    if (!out || outLen == 0) return;
    snprintf(out, outLen, "%s", "<none>");
    if (!r_is_objc_ptr(obj)) return;
    uint64_t cls = r_dlsym_call(R_TIMEOUT, "object_getClass", obj, 0, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(cls)) return;
    uint64_t name = r_dlsym_call(R_TIMEOUT, "class_getName", cls, 0, 0, 0, 0, 0, 0, 0);
    if (!name) return;
    uint64_t heap = r_dlsym_call(R_TIMEOUT, "strdup", name, 0, 0, 0, 0, 0, 0, 0);
    if (!heap) return;
    if (ch_remote_read(heap, out, outLen - 1)) out[outLen - 1] = '\0';
    r_free(heap);
}

void ch_log_target(const char *label, uint64_t obj)
{
    char cls[96];
    ch_read_class_name(obj, cls, sizeof(cls));
    ch_logf("[DST:APPLIB]   %-24s obj=0x%llx class=%s\n", label, obj, cls);
}

uint64_t ch_resolve_ivar_target(uint64_t obj, uint64_t cls, const char *name)
{
    if (!r_is_objc_ptr(obj) || !r_is_objc_ptr(cls) || !name) return 0;

    uint64_t nameMem = r_alloc_str(name);
    if (!nameMem) return 0;
    uint64_t ivar = r_dlsym_call(100, "class_getInstanceVariable",
                                 cls, nameMem, 0, 0, 0, 0, 0, 0);
    r_free(nameMem);
    if (!ivar) {
        ch_logf("[DST]   %s: ivar not found\n", name);
        return 0;
    }

    uint64_t offset = r_dlsym_call(100, "ivar_getOffset",
                                   ivar, 0, 0, 0, 0, 0, 0, 0);
    if (!offset) {
        ch_logf("[DST]   %s: offset=0\n", name);
        return 0;
    }
    return obj + offset;
}

// No settle sleep after these pokes or the main-thread setters below: an ivar
// write is a plain memory write, and r_msg2_main waits for the setter to
// finish. The fixed 50 ms that used to follow each one was most of the time
// Disable Icon Fly-In, Zero Wake Animation and Zero Backlight Fade took.
bool ch_poke_pointer_ivar(uint64_t obj, uint64_t cls, const char *name, uint64_t value)
{
    uint64_t target = ch_resolve_ivar_target(obj, cls, name);
    if (!target) return false;
    ch_journal_write(target, &value, sizeof(value), obj, cls);
    if (!ch_remote_write(target, &value, sizeof(value))) return false;
    uint64_t readback = ch_remote_read64(target);
    ch_logf("[DST]   %-40s @ 0x%llx -> 0x%llx\n", name, target, readback);
    return readback == value;
}

bool ch_poke_bool_ivar(uint64_t obj, uint64_t cls, const char *name, bool value)
{
    if (!r_is_objc_ptr(obj) || !r_is_objc_ptr(cls) || !name) return false;

    uint64_t nameMem = r_alloc_str(name);
    uint64_t ivar = nameMem
        ? r_dlsym_call(100, "class_getInstanceVariable",
                       cls, nameMem, 0, 0, 0, 0, 0, 0)
        : 0;
    r_free(nameMem);
    if (!ivar) return false;

    // Only write actual Objective-C BOOL/bool ivars. This avoids treating a
    // similarly named object or integer field as a one-byte flag.
    uint64_t types = r_dlsym_call(100, "ivar_getTypeEncoding",
                                  ivar, 0, 0, 0, 0, 0, 0, 0);
    uint64_t typesCopy = types
        ? r_dlsym_call(100, "strdup", types, 0, 0, 0, 0, 0, 0, 0)
        : 0;
    char encoding[8] = {0};
    bool encodingOK = typesCopy &&
        ch_remote_read(typesCopy, encoding, sizeof(encoding) - 1);
    r_free(typesCopy);
    if (!encodingOK ||
        (encoding[0] != 'B' && encoding[0] != 'c' && encoding[0] != 'C')) {
        return false;
    }

    uint64_t offset = r_dlsym_call(100, "ivar_getOffset",
                                   ivar, 0, 0, 0, 0, 0, 0, 0);
    if (!offset) return false;
    uint8_t byte = value ? 1 : 0;
    uint64_t target = obj + offset;
    ch_journal_write(target, &byte, 1, obj, cls);
    if (!ch_remote_write(target, &byte, sizeof(byte))) return false;
    uint8_t readback = 0xff;
    if (!ch_remote_read(target, &readback, sizeof(readback))) return false;
    ch_logf("[DST:APPLIB]   %s @ 0x%llx -> %u\n",
           name, target, (unsigned)readback);
    return readback == byte;
}


// Replace a zero-argument method with -[NSObject isProxy], which returns NO.
// For BOOL getters that reads as NO; for an integer count it reads as 0. Used on
// iOS 17, where the App Library page is not controlled by any writable property
// -- the class dump showed getters with no matching setters -- so the only way
// to switch it off is to change what the getters answer.
bool ch_force_method_zero(const char *className, const char *selectorName)
{
    uint64_t cls = r_class(className);
    uint64_t selector = r_sel(selectorName);
    uint64_t NSObject = r_class("NSObject");
    uint64_t falseSelector = r_sel("isProxy");
    if (!r_is_objc_ptr(cls) || !selector || !r_is_objc_ptr(NSObject) || !falseSelector) {
        ch_logf("[DST:APPLIB] hook %s.%s: class/selector unavailable\n",
               className, selectorName);
        return false;
    }
    uint64_t method = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                                   cls, selector, 0, 0, 0, 0, 0, 0);
    uint64_t falseMethod = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                                        NSObject, falseSelector, 0, 0, 0, 0, 0, 0);
    uint64_t falseIMP = falseMethod
        ? r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                       falseMethod, 0, 0, 0, 0, 0, 0, 0)
        : 0;
    if (!method || !falseIMP) {
        ch_logf("[DST:APPLIB] hook %s.%s unavailable (method=0x%llx falseIMP=0x%llx)\n",
               className, selectorName, method, falseIMP);
        return false;
    }
    uint64_t oldIMP = r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                                   method, falseIMP, 0, 0, 0, 0, 0, 0);
    ch_logf("[DST:APPLIB] hooked %s.%s oldIMP=0x%llx\n", className, selectorName, oldIMP);
    if (oldIMP) ch_journal_method(method, oldIMP, falseIMP);
    return oldIMP != 0;
}

bool ch_poke_double_ivar(uint64_t obj, uint64_t cls, const char *name, double value)
{
    uint64_t target = ch_resolve_ivar_target(obj, cls, name);
    if (!target) return false;

    union { double d; uint64_t u; } out = { .d = value };
    ch_journal_write(target, &out.u, sizeof(out.u), obj, cls);
    if (!ch_remote_write(target, &out.u, sizeof(out.u))) return false;

    // remote_read64 is a memory read, not a remote call: r_last_call_ok()
    // would report some earlier call. The value comparison is the check.
    union { uint64_t u; double d; } readback = { .u = ch_remote_read64(target) };
    ch_logf("[DST]   %-40s @ 0x%llx -> %f\n", name, target, readback.d);
    return readback.u == out.u;
}


static bool ch_isa_matches(uint64_t obj, uint64_t cls)
{
    if (!obj || !cls) return true;
    uint64_t isa = 0;
    if (!ch_remote_read(obj, &isa, sizeof(isa))) return false;
    return isa == cls ||
           (isa & 0x0000000ffffffff8ULL) == cls ||
           (isa & 0x007ffffffffffff8ULL) == cls;
}

// Another tweak still journaled at the same place keeps it changed.
static bool ch_journal_shared(NSDictionary *journal, NSString *me, NSString *type, NSString *addr)
{
    NSDictionary *tweaks = journal[@"tweaks"];
    for (NSString *name in tweaks) {
        if ([name isEqualToString:me]) continue;
        for (NSDictionary *e in tweaks[name]) {
            if ([e[@"t"] isEqual:type] && [e[@"a"] isEqual:addr]) return true;
        }
    }
    return false;
}


bool ch_tweak_undo(CHTweak tweak)
{
    if (tweak < 0 || tweak >= CHTweakCount) return false;
    int pid = remote_call_current_pid();
    if (pid <= 0) return false;
    NSString *me = kCHTweakNames[tweak];

    NSMutableDictionary *journal = nil;
    NSArray *entries = nil;
    @synchronized (kCHJournalKey) {
        journal = ch_journal_load();
        if (!ch_journal_is_for(journal, pid)) {
            // Journaled for an earlier SpringBoard: those changes are gone.
            if (journal) [NSUserDefaults.standardUserDefaults removeObjectForKey:kCHJournalKey];
            ch_logf("[DST:UNDO] %s: nothing to put back in this SpringBoard\n", me.UTF8String);
            return true;
        }
        entries = [journal[@"tweaks"][me] copy] ?: @[];
    }

    int restored = 0, kept = 0, changed = 0;
    for (NSDictionary *e in entries.reverseObjectEnumerator) {
        NSString *type = e[@"t"];
        if ([type isEqualToString:@"x"]) continue;
        if (ch_journal_shared(journal, me, type, e[@"a"])) { kept++; continue; }
        uint64_t addr = ch_unhex(e[@"a"]);
        uint64_t orig = ch_unhex(e[@"o"]);
        uint64_t patched = ch_unhex(e[@"p"]);
        if ([type isEqualToString:@"m"]) {
            uint64_t current = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                            addr, 0, 0, 0, 0, 0, 0, 0);
            if (current != patched || !orig) { changed++; continue; }
            r_dlsym_call(R_TIMEOUT, "method_setImplementation", addr, orig, 0, 0, 0, 0, 0, 0);
            restored++;
            continue;
        }
        int size = [e[@"n"] intValue];
        if (size != 1 && size != 4 && size != 8) continue;
        if (!ch_isa_matches(ch_unhex(e[@"obj"]), ch_unhex(e[@"cls"]))) { changed++; continue; }
        uint64_t current = 0;
        // Something else has written it since: leave its value.
        if (!ch_remote_read(addr, &current, (uint64_t)size) || current != patched) { changed++; continue; }
        if (ch_remote_write(addr, &orig, (uint64_t)size)) restored++;
    }

    if (tweak == CHTweakDoubleTapLock) {
        ch_remove_double_tap_to_lock();
    } else if (tweak == CHTweakAppLibrary && restored > 0) {
        uint64_t clsIC = r_class("SBIconController");
        uint64_t ctrl = r_is_objc_ptr(clsIC) ? r_msg2(clsIC, "sharedInstance", 0, 0, 0, 0) : 0;
        uint64_t rootFC = ch_try_msg0(ch_try_msg0(ctrl, "iconManager"), "rootFolderController");
        ch_refresh_root_folder_after_app_library_change(rootFC, ch_try_msg0(rootFC, "rootFolderView"));
    }

    @synchronized (kCHJournalKey) {
        NSMutableDictionary *now = ch_journal_load();
        if (ch_journal_is_for(now, pid)) {
            [now[@"tweaks"] removeObjectForKey:me];
            ch_journal_save(now);
        }
    }
    ch_logf("[DST:UNDO] %s: restored=%d kept-for-other-tweak=%d changed-since=%d\n",
           me.UTF8String, restored, kept, changed);
    return true;
}


bool ch_tweak_undo_pending_i(int tweak)
{
    return ch_tweak_undo_pending((CHTweak)tweak);
}

bool ch_tweak_undo_i(int tweak)
{
    return ch_tweak_undo((CHTweak)tweak);
}
