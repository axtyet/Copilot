package helper

import "github.com/chenhg5/linker/internal/localpipe"

// Paths of the installed Windows helper. Plist is unused on Windows.
type Paths struct {
	Socket, Dir, Binary, Plist string
}

func PathsFor(label string) Paths {
	_, binary, dir, pipe, err := localpipe.ServiceLocation(label)
	if err != nil {
		return Paths{}
	}
	return Paths{Socket: pipe, Dir: dir, Binary: binary}
}
