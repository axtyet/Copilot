package integration

import (
	"testing"

	"github.com/chenhg5/linker/internal/api"
)

func TestSurgeImportCLI(t *testing.T) {
	h := newHarness(t)
	conf := "[Proxy]\nExample = http, 192.0.2.1, 8080\n[Rule]\nFINAL,Example\n"
	var before, after api.Profile
	h.ok(&before, "profile", "get")
	code, _, _ := h.runIn(conf, "profile", "import-surge", "--file", "-", "--dry-run")
	if code != 10 {
		t.Fatalf("dry-run exit %d", code)
	}
	h.ok(&after, "profile", "get")
	if before.Revision != after.Revision {
		t.Fatal("dry-run changed profile")
	}
	code, _, errText := h.runIn(conf, "profile", "import-surge", "--file", "-")
	if code != 0 {
		t.Fatalf("import failed: %d %s", code, errText)
	}
	h.ok(&after, "profile", "get")
	if before.Revision == after.Revision {
		t.Fatal("profile not imported")
	}
}
