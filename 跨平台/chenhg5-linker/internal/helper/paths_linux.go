package helper

import "path/filepath"

// Paths of a helper installed under label.
type Paths struct {
	// Unit is the systemd service file.
	Socket, Dir, Binary, Unit string
}

// PathsFor returns where the helper with label lives on this system.
func PathsFor(label string) Paths {
	return Paths{
		Socket: filepath.Join("/run", label+".sock"),
		Dir:    filepath.Join("/var/lib", label),
		Binary: filepath.Join("/usr/local/lib", label, "linker"),
		Unit:   filepath.Join("/etc/systemd/system", label+".service"),
	}
}
