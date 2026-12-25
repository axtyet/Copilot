// Package appicon finds the icon of the app an executable belongs to, as a
// PNG, so the UI can show "Google Chrome" with Chrome's icon instead of a
// letter. Icons are cached on disk; executables without an app icon (system
// daemons, command-line tools) report ErrNoIcon.
package appicon

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"sync"
)

// ErrNoIcon means the executable has no icon of its own.
var ErrNoIcon = errors.New("no app icon")

// Size is the edge of the PNG produced, in pixels (2x for 32 pt).
const Size = 64

// Cache extracts icons once and keeps them in dir.
type Cache struct {
	dir string
	mu  sync.Mutex
	bad map[string]bool // executables known to have no icon
}

// NewCache keeps icons in dir.
func NewCache(dir string) *Cache { return &Cache{dir: dir, bad: map[string]bool{}} }

// Get returns the PNG icon for exe.
func (c *Cache) Get(exe string) ([]byte, error) {
	src := iconSource(exe)
	if src == "" {
		return nil, ErrNoIcon
	}
	sum := sha256.Sum256([]byte(src))
	file := filepath.Join(c.dir, hex.EncodeToString(sum[:12])+".png")
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.bad[src] {
		return nil, ErrNoIcon
	}
	if b, err := os.ReadFile(file); err == nil && len(b) > 0 {
		return b, nil
	}
	if err := os.MkdirAll(c.dir, 0o700); err != nil {
		return nil, err
	}
	if err := extract(src, file); err != nil {
		c.bad[src] = true
		_ = os.Remove(file)
		return nil, ErrNoIcon
	}
	b, err := os.ReadFile(file)
	if err != nil || len(b) == 0 {
		c.bad[src] = true
		return nil, ErrNoIcon
	}
	return b, nil
}
