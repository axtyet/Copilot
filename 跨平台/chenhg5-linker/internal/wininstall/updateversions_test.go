package wininstall

import (
	"errors"
	"testing"

	"github.com/chenhg5/linker/internal/update"
)

// TestUpdateVersions: the all-users update's version check, with
// versions as releases and version resources write them.
func TestUpdateVersions(t *testing.T) {
	for _, c := range []struct {
		have, want string
		ok         bool
		notNewer   bool
	}{
		{"v0.7.24", "v0.7.25", true, false},
		{"0.7.24", "v0.7.25", true, false},
		{"v0.7.24.0", "v0.7.25", true, false}, // a fourth field, as in a file version
		{"v0.7.25", "v0.7.100", true, false},
		{"v0.7.100", "v1.0.0", true, false},
		{"v0.7.26", "v0.7.27", true, false},
		{"v0.7.25", "v0.7.25", false, true},
		{"v0.7.25.0", "v0.7.25", false, true},
		{"v0.7.100", "v0.7.25", false, true},
		{"v1.0.0", "v0.7.100", false, true},
		// Not readable: never taken for an older version.
		{"v0.7", "v0.7.25", false, false},
		{"dev", "v0.7.25", false, false},
		{"v0.7.24", "latest", false, false},
	} {
		err := updateVersions(c.have, c.want)
		if (err == nil) != c.ok || errors.Is(err, errNotNewer) != c.notNewer {
			t.Errorf("updateVersions(%q, %q) = %v", c.have, c.want, err)
		}
	}
}

// TestNewerReleaseNumbers: the comparison itself, by number, not text.
func TestNewerReleaseNumbers(t *testing.T) {
	for _, c := range []struct {
		current, latest string
		want            bool
	}{
		{"v0.7.24", "v0.7.25", true},
		{"v0.7.25", "v0.7.100", true},
		{"v0.7.100", "v0.7.25", false},
		{"v0.7.100", "v1.0.0", true},
		{"v0.7.24.0", "v0.7.25", true},
		{"v0.7.25", "v0.7.25.0", false},
		{"v0.7", "v0.7.25", false},
	} {
		if got := update.Newer(c.current, c.latest); got != c.want {
			t.Errorf("Newer(%q, %q) = %v", c.current, c.latest, got)
		}
	}
}
