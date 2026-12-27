package wininstall

import (
	"os"
	"strings"
	"testing"

	"golang.org/x/sys/windows"
)

// TestVersionStringCountsCharacters: VerQueryValue gives a string's
// length in characters, terminator included; the whole string is read.
func TestVersionStringCountsCharacters(t *testing.T) {
	for _, v := range []string{"v0.7.24", "v0.7.100", "v1.0.0", "0.7.24.0"} {
		u, _ := windows.UTF16FromString(v) // with its terminator
		if got := versionString(u); got != v {
			t.Errorf("with terminator: %q, want %q", got, v)
		}
		if got := versionString(u[:len(u)-1]); got != v {
			t.Errorf("without terminator: %q, want %q", got, v)
		}
	}
}

// TestFileVersionStringWhole: a real file's version string is read whole,
// matching its numeric version.
func TestFileVersionStringWhole(t *testing.T) {
	dir, err := windows.GetSystemDirectory()
	if err != nil {
		t.Fatal(err)
	}
	p := dir + `\notepad.exe`
	if _, err := os.Stat(p); err != nil {
		t.Skip("no notepad.exe")
	}
	v, err := fileVersionString(p, "ProductVersion")
	if err != nil {
		t.Fatal(err)
	}
	// Windows writes all four numbers: 10.0.<build>.<revision>.
	if strings.Count(v, ".") < 3 {
		t.Errorf("ProductVersion %q is cut short", v)
	}
}
