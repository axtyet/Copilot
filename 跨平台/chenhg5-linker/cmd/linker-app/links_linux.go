package main

import "os"

// singleInstanceAvailable: Wails' lock on Linux uses the D-Bus session
// bus, and without one it would stop the app. There, a second launch
// finds the running daemon and exits instead.
func singleInstanceAvailable() bool { return os.Getenv("DBUS_SESSION_BUS_ADDRESS") != "" }
