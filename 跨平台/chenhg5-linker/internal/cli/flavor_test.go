package cli

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/helper"
)

func TestPreviewDefaultsAreIsolated(t *testing.T) {
	old := Flavor
	t.Cleanup(func() { Flavor = old })
	t.Setenv("LINKER_HOME", "")
	dir, err := os.UserConfigDir()
	if err != nil {
		t.Fatal(err)
	}
	for _, flavor := range []string{"", "preview"} {
		Flavor = flavor
		folder, label, addr := "linker", helper.Label, "127.0.0.1:9097"
		if flavor == "preview" {
			folder, label, addr = "linker-preview", helper.PreviewLabel, "127.0.0.1:9098"
		}
		home, err := defaultHome()
		if err != nil || home != filepath.Join(dir, folder) || defaultHelperLabel() != label || defaultAPIAddr() != addr {
			t.Fatalf("flavor %q: wrong home/helper/API defaults: %q %v", flavor, home, err)
		}
	}
	t.Setenv("LINKER_HOME", t.TempDir())
	if home, err := defaultHome(); err != nil || home != os.Getenv("LINKER_HOME") {
		t.Fatal("explicit test home ignored", err)
	}
}
