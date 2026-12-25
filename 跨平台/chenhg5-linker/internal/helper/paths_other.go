//go:build !darwin && !linux && !windows

package helper

// Paths of a helper installed under label.
type Paths struct {
	Socket, Dir, Binary, Plist string
}

// PathsFor: the helper runs on macOS and Linux only for now.
func PathsFor(string) Paths { return Paths{} }
