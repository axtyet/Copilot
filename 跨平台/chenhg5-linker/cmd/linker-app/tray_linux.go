package main

import (
	"github.com/godbus/dbus/v5"
)

// trayShown reports whether the desktop shows tray icons: Linux tray icons
// are StatusNotifierItems, which appear only where something watches for
// them (KDE, XFCE, Cinnamon, Budgie, Ubuntu's GNOME with its AppIndicator
// extension; not plain GNOME).
func trayShown() bool {
	conn, err := dbus.SessionBus()
	if err != nil {
		return false
	}
	var has bool
	err = conn.BusObject().Call("org.freedesktop.DBus.NameHasOwner", 0, "org.kde.StatusNotifierWatcher").Store(&has)
	return err == nil && has
}
