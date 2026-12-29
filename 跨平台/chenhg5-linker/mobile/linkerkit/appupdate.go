package linkerkit

import "sync"

var appUpdates struct {
	sync.Mutex
	version, feed string
}

// SetAppVersion tells Linker the app's own version (1.0.0) when the app
// comes from GitHub, so that it looks for newer releases of the Android
// app. Call it before NewManager. Do not call it in a build that a store
// updates. feed is "" for GitHub, or for tests the address of another
// repository's latest release.
func SetAppVersion(version, feed string) {
	appUpdates.Lock()
	defer appUpdates.Unlock()
	appUpdates.version, appUpdates.feed = version, feed
}

func appUpdate() (version, feed string) {
	appUpdates.Lock()
	defer appUpdates.Unlock()
	return appUpdates.version, appUpdates.feed
}
