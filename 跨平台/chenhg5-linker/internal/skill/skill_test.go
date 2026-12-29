package skill

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestInstall(t *testing.T) {
	home := t.TempDir()
	if !strings.HasPrefix(string(Content), "---\nname: linker\n") {
		t.Fatal("SKILL.md must start with frontmatter naming the skill")
	}
	// No agent dirs: defaults to Claude Code.
	got, err := Install(home, nil, true)
	if err != nil || len(got) != 1 || got[0].Agent != "claude" || got[0].Status != "installed" {
		t.Fatalf("dry run = %+v, %v", got, err)
	}
	if _, err := os.Stat(got[0].Path); err == nil {
		t.Fatal("dry run wrote a file")
	}
	// Both agent dirs exist: "all" installs both.
	_ = os.MkdirAll(filepath.Join(home, ".claude"), 0o755)
	_ = os.MkdirAll(filepath.Join(home, ".codex"), 0o755)
	got, err = Install(home, []string{"all"}, false)
	if err != nil || len(got) != 2 {
		t.Fatalf("install = %+v, %v", got, err)
	}
	for _, g := range got {
		b, err := os.ReadFile(g.Path)
		if err != nil || string(b) != string(Content) {
			t.Fatalf("%s not written", g.Path)
		}
	}
	got, _ = Install(home, []string{"claude"}, false)
	if got[0].Status != "unchanged" {
		t.Fatalf("second install = %+v", got)
	}
	if _, err := Install(home, []string{"cursor"}, false); err == nil {
		t.Fatal("expected unknown agent error")
	}
}

// universal is ~/.agents/skills: chosen by name, and by "all" only when
// that directory already exists, which the result says.
func TestInstallUniversal(t *testing.T) {
	home := t.TempDir()
	_ = os.MkdirAll(filepath.Join(home, ".codex"), 0o755)
	got, err := Install(home, nil, false)
	if err != nil || len(got) != 1 || got[0].Agent != "codex" {
		t.Fatalf("all without ~/.agents/skills = %+v, %v", got, err)
	}
	// ~/.agents alone is not enough.
	_ = os.MkdirAll(filepath.Join(home, ".agents"), 0o755)
	if got, _ := Install(home, []string{"all"}, true); len(got) != 1 {
		t.Fatalf("all with ~/.agents only = %+v", got)
	}
	got, err = Install(home, []string{"universal", "universal"}, true)
	want := filepath.Join(home, ".agents", "skills", "linker", "SKILL.md")
	if err != nil || len(got) != 1 || got[0].Path != want || got[0].Status != "installed" || got[0].Note != "" {
		t.Fatalf("universal dry run = %+v, %v", got, err)
	}
	if _, err := os.Stat(filepath.Join(home, ".agents", "skills")); err == nil {
		t.Fatal("dry run made the directory")
	}
	got, err = Install(home, []string{"universal"}, false)
	if err != nil || got[0].Status != "installed" {
		t.Fatalf("universal = %+v, %v", got, err)
	}
	fi, err := os.Stat(want)
	if err != nil || fi.Mode().Perm() != 0o644 && os.PathSeparator == '/' {
		t.Fatalf("written %v, %v", fi, err)
	}
	// Now ~/.agents/skills exists: all includes it, with a note.
	got, err = Install(home, []string{"all"}, false)
	if err != nil || len(got) != 2 || got[0].Agent != "codex" || got[1].Agent != "universal" || got[1].Status != "unchanged" || got[1].Note == "" {
		t.Fatalf("all with ~/.agents/skills = %+v, %v", got, err)
	}
	// An old copy is replaced.
	_ = os.WriteFile(want, []byte("old"), 0o644)
	if got, _ := Install(home, []string{"universal"}, false); got[0].Status != "updated" {
		t.Fatalf("over an old copy = %+v", got)
	}
	if b, _ := os.ReadFile(want); string(b) != string(Content) {
		t.Fatal("old copy kept")
	}
}
