package helper

import "path/filepath"

// Paths of a helper installed under label.
type Paths struct {
	Socket, Dir, Binary, Plist string
}

// PathsFor returns where the helper with label lives on this system.
func PathsFor(label string) Paths {
	return Paths{
		Socket: filepath.Join("/var/run", label+".sock"),
		Dir:    filepath.Join("/Library/Application Support", label),
		Binary: filepath.Join("/Library/PrivilegedHelperTools", label),
		Plist:  filepath.Join("/Library/LaunchDaemons", label+".plist"),
	}
}
