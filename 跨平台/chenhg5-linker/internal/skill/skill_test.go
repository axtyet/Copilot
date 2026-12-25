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
