#!/usr/bin/env python3
"""Raise macOS desktop Jetsam priorities/limits for key processes on iPadOS kernels.

j217/j218 run the iPadOS kernel (CONFIG_JETSAM) with macOS userland. macOS launchd's
jetsam table leaves display/input/login processes at Mac bands, which are too low for
the iOS memorystatus killer. This raises selected bands (only raises, never lowers)
and relaxes the tight soft limits of hidd/loginwindow, following the refract j81
PR #71 approach. Apply to a staged rootfs (contains System/Library/LaunchDaemons/
com.apple.jetsamproperties.*.plist) or directly to a jetsam plist file.
"""
from __future__ import annotations
import plistlib, sys, os
from pathlib import Path

TARGETS = [
    ('Daemon', 'com.apple.WindowServer', 190),
    ('Daemon', 'com.apple.hidd', 190),
    ('Daemon', 'com.apple.watchdogd', 190),
    ('App', 'com.apple.loginwindow', 180),
    ('Daemon', 'com.apple.configd', 180),
    ('Daemon', 'com.apple.logd', 180),
    ('Daemon', 'com.apple.runningboardd', 180),
    ('Daemon', 'com.apple.coreservicesd', 180),
    ('Daemon', 'com.apple.opendirectoryd', 180),
    ('Daemon', 'com.apple.securityd', 180),
    ('Daemon', 'com.apple.UserEventAgent-System', 180),
    ('Daemon', 'com.apple.diskarbitrationd', 180),
    ('Daemon', 'com.apple.fseventsd', 180),
    ('Daemon', 'com.apple.powerd', 180),
    ('Daemon', 'com.apple.kernelmanagerd', 180),
    ('Daemon', 'com.apple.driverkitd', 180),
    ('Daemon', 'com.apple.mobile.keybagd', 180),
    ('Daemon', 'com.apple.cfprefsd.xpc.daemon', 180),
    ('Daemon', 'com.apple.distnoted.xpc.daemon', 180),
    ('Daemon', 'com.apple.trustd', 180),
    ('Daemon', 'com.apple.tccd.system', 180),
    ('Daemon', 'com.apple.sandboxd', 180),
    ('Daemon', 'com.apple.audio.coreaudiod', 120),
    ('Daemon', 'com.apple.bluetoothd', 120),
    ('Daemon', 'com.apple.airportd', 120),
    ('Daemon', 'com.apple.mDNSResponder', 120),
    ('Daemon', 'com.apple.oscard', 120),
    ('App', 'com.apple.Dock.agent', 110),
    ('App', 'com.apple.SystemUIServer.agent', 110),
    ('App', 'com.apple.controlcenter', 110),
    ('App', 'com.apple.notificationcenterui.agent', 110),
    ('App', 'com.apple.finder', 110),
    ('App', 'com.apple.Finder', 110),
]
# (default category, label, min soft limit MB). -1 (unlimited) is left untouched.
RELAX = [
    ('Daemon', 'com.apple.WindowServer', 1536),
    ('Daemon', 'com.apple.hidd', 1536),
    ('App', 'com.apple.loginwindow', 1536),
]
SOFT = ('ActiveSoftMemoryLimit', 'InactiveSoftMemoryLimit')
HARD = ('ActiveHardMemoryLimit', 'InactiveHardMemoryLimit')

def find_plist(arg: str) -> Path:
    p = Path(arg)
    if p.is_file():
        return p
    daemons = p / 'System/Library/LaunchDaemons'
    found = sorted(daemons.glob('com.apple.jetsamproperties.*.plist'))
    if len(found) != 1:
        raise SystemExit(f'expected exactly one jetsamproperties plist under {daemons}, found {len(found)}')
    return found[0]

def entries(v4, default_cat, label):
    cats = [c for c, cat in v4.items()
            if isinstance(cat, dict) and isinstance(cat.get('Override'), dict) and label in cat['Override']]
    if not cats:
        cats = [default_cat]
    out = []
    for name in cats:
        cat = v4.setdefault(name, {'Default': {'Global': {}}, 'Override': {}})
        ov = cat.setdefault('Override', {})
        e = ov.get(label)
        if not isinstance(e, dict):
            e = {}
            ov[label] = e
        out.append((name, ov, e))
    return out

def raise_prio(v4, default_cat, label, want, changes):
    for name, ov, e in entries(v4, default_cat, label):
        glob = ov.get('Global') if isinstance(ov.get('Global'), dict) else {}
        cur = e.get('JetsamPriority', glob.get('JetsamPriority', 0))
        if not isinstance(cur, (int, float)) or isinstance(cur, bool):
            cur = 0
        if want > cur:
            e['JetsamPriority'] = want
            changes.append(f'{name}/{label}: JetsamPriority {cur} -> {want}')

def relax_limits(v4, default_cat, label, mb, changes):
    for name, ov, e in entries(v4, default_cat, label):
        for k in SOFT:
            cur = e.get(k)
            if isinstance(cur, (int, float)) and not isinstance(cur, bool):
                if cur == -1:
                    continue  # unlimited
                if cur >= mb:
                    continue
            e[k] = mb
            changes.append(f'{name}/{label}: {k} {cur!r} -> {mb}')
        for k in HARD:
            if k in e:
                del e[k]
                changes.append(f'{name}/{label}: removed {k}')

def main() -> int:
    if len(sys.argv) != 2:
        print(f'usage: {sys.argv[0]} <staged-rootfs-or-jetsam-plist>', file=sys.stderr)
        return 2
    p = find_plist(sys.argv[1])
    raw = p.read_bytes()
    fmt = plistlib.FMT_BINARY if raw.startswith(b'bplist00') else plistlib.FMT_XML
    table = plistlib.loads(raw)
    v4 = table.get('Version4')
    if not isinstance(v4, dict):
        raise SystemExit(f'{p}: no Version4 dict')
    changes = []
    for cat, label, want in TARGETS:
        raise_prio(v4, cat, label, want, changes)
    for cat, label, mb in RELAX:
        relax_limits(v4, cat, label, mb, changes)
    if not changes:
        print(f'{p}: already up to date (no changes)')
        return 0
    tmp = p.with_name(p.name + '.tmp')
    tmp.write_bytes(plistlib.dumps(table, fmt=fmt, sort_keys=False))
    os.chmod(tmp, p.stat().st_mode & 0o777)
    os.replace(tmp, p)
    print(f'{p}: {len(changes)} change(s)')
    for c in changes:
        print('  ' + c)
    return 0

if __name__ == '__main__':
    sys.exit(main())