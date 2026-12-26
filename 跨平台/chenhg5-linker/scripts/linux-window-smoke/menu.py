#!/usr/bin/env python3
# Prints the labels of Linker's tray menu, one per line, as a desktop reads
# them over D-Bus (com.canonical.dbusmenu). Nothing when the menu is empty;
# exits 1 when no tray icon is on the session bus.
import sys
from gi.repository import Gio, GLib

bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)


def call(name, path, iface, method, args=None):
    return bus.call_sync(name, path, iface, method, args, None, 0, 5000, None).unpack()


names = call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames")[0]
trays = [n for n in names if n.startswith("org.kde.StatusNotifierItem-")]
if not trays:
    sys.exit(1)
_, root = call(trays[0], "/StatusNotifierMenu", "com.canonical.dbusmenu", "GetLayout", GLib.Variant("(iias)", (0, -1, [])))
for _, props, _ in root[2]:
    if props.get("label"):
        print(props["label"])
