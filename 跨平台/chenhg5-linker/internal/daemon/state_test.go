package daemon

import (
	"encoding/json"
	"os"
	"testing"
)

// Linker may end while it saves: at every moment the file on disk must be
// whole, the old one or the new one.
func TestStateFileIsNeverCutShort(t *testing.T) {
	s, err := New(testStateConfig(t.TempDir()))
	if err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	s.saveState()
	s.mu.Unlock()
	stop, done := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(done)
		for {
			select {
			case <-stop:
				return
			default:
				s.mu.Lock()
				s.saveState()
				s.mu.Unlock()
			}
		}
	}()
	defer func() { close(stop); <-done }()
	read := 0
	for range 3000 {
		b, err := os.ReadFile(s.statePath())
		if err != nil {
			continue // Windows: being replaced right now
		}
		read++
		if !json.Valid(b) {
			t.Fatalf("state.json is cut short: %d bytes", len(b))
		}
	}
	if read == 0 {
		t.Fatal("state.json was never readable")
	}
}

// A file that cannot be read is kept, not replaced by the next save.
func TestBrokenStateFileIsKept(t *testing.T) {
	home := t.TempDir()
	const cut = `{"lightweight_window": true, "global_hot`
	if err := os.WriteFile(home+"/state.json", []byte(cut), 0o600); err != nil {
		t.Fatal(err)
	}
	s, err := New(testStateConfig(home))
	if err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	s.saveState()
	s.mu.Unlock()
	if b, _ := os.ReadFile(home + "/state.json.broken"); string(b) != cut {
		t.Fatalf("the broken file was not kept: %q", b)
	}
	if b, _ := os.ReadFile(home + "/state.json"); !json.Valid(b) {
		t.Fatalf("the new file is not valid: %q", b)
	}
}

func testStateConfig(home string) Config {
	return Config{Home: home, Core: nopCore{}, SystemProxy: nopProxy{}}
}
