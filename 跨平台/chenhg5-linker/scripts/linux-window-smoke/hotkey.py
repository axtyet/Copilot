#!/usr/bin/env python3
# Says why Ctrl+Alt+Shift+F10 may have done nothing, seen from outside the app:
# does the display's keymap have the key, does some client hold the
# combination (X refuses a second grab), and with the argument "press", does a
# press sent the way run.sh sends it reach a grab at all (tried with F9, which
# nothing here uses). Prints one line per question. Needs libX11 and xdotool.
import ctypes
import subprocess
import sys
import time

BAD_ACCESS, KEY_PRESS = 10, 2
SHIFT, LOCK, CONTROL, ALT, NUM = 1 << 0, 1 << 1, 1 << 2, 1 << 3, 1 << 4
MODS = CONTROL | ALT | SHIFT


class ErrorEvent(ctypes.Structure):
    _fields_ = [("type", ctypes.c_int), ("display", ctypes.c_void_p), ("resourceid", ctypes.c_ulong),
                ("serial", ctypes.c_ulong), ("error_code", ctypes.c_ubyte), ("request_code", ctypes.c_ubyte),
                ("minor_code", ctypes.c_ubyte)]


x = ctypes.CDLL("libX11.so.6")
x.XOpenDisplay.restype = ctypes.c_void_p
x.XDefaultRootWindow.restype = x.XStringToKeysym.restype = ctypes.c_ulong
x.XKeysymToKeycode.restype = ctypes.c_ubyte
x.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
x.XDefaultRootWindow.argtypes = x.XPending.argtypes = [ctypes.c_void_p]
x.XGrabKey.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_uint, ctypes.c_ulong] + [ctypes.c_int] * 3
x.XUngrabKey.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_uint, ctypes.c_ulong]
x.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
x.XNextEvent.argtypes = [ctypes.c_void_p, ctypes.c_void_p]

errors = []


@ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.POINTER(ErrorEvent))
def on_error(_, event):
    errors.append(event.contents.error_code)
    return 0


d = x.XOpenDisplay(None)
if not d:
    raise SystemExit("display: cannot connect")
x.XSetErrorHandler(on_error)
root = x.XDefaultRootWindow(d)


def grab(code):
    """Error codes of grabbing the combination with every Caps/Num Lock state."""
    errors.clear()
    for lock in (0, LOCK, NUM, LOCK | NUM):
        x.XGrabKey(d, code, MODS | lock, root, 0, 1, 1)
    x.XSync(d, 0)
    return list(errors)


def ungrab(code):
    for lock in (0, LOCK, NUM, LOCK | NUM):
        x.XUngrabKey(d, code, MODS | lock, root)
    x.XSync(d, 0)


f10, f9 = (x.XKeysymToKeycode(d, x.XStringToKeysym(k)) for k in (b"F10", b"F9"))
print(f"keymap: F10 is keycode {f10}" if f10 else "keymap: NO keycode for F10, so nothing can register it")
if f10:
    failed = grab(f10)
    ungrab(f10)
    if not failed:
        print("shortcut: FREE, no client holds it")
    elif BAD_ACCESS in failed:
        print(f"shortcut: held by a client ({len(failed)} of 4 lock states)")
    else:
        print(f"shortcut: the grab failed with X error codes {failed}")
if "press" not in sys.argv[1:]:
    pass
elif f9 and not grab(f9):
    sent = subprocess.run(["xdotool", "key", "--clearmodifiers", "ctrl+alt+shift+F9"], capture_output=True, text=True)
    event, got, end = (ctypes.c_long * 24)(), None, time.time() + 2
    while got is None and time.time() < end:
        if x.XPending(d):
            x.XNextEvent(d, event)
            if ctypes.cast(event, ctypes.POINTER(ctypes.c_int))[0] == KEY_PRESS:
                got = True
        else:
            time.sleep(0.05)
    print("test press (F9): arrives" if got else f"test press (F9): does NOT arrive; xdotool exit {sent.returncode} {sent.stderr.strip()}")
else:
    print("test press (F9): not tried, F9 cannot be grabbed")
