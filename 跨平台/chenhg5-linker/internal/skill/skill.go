// Package skill holds the agent skill that teaches Claude Code, Codex and
// similar agents to drive Linker, and installs it where they look for skills.
package skill

import (
	_ "embed"
	"errors"
	"os"
	"path/filepath"
)

// Content is the skill file (SKILL.md).
//
//go:embed SKILL.md
var Content []byte

// Agents maps an agent name to its skills directory under the home directory.
// universal is the shared ~/.agents/skills that several agents read.
var Agents = map[string]string{
	"claude":    filepath.Join(".claude", "skills"),
	"codex":     filepath.Join(".codex", "skills"),
	"universal": filepath.Join(".agents", "skills"),
}

// Installed is one written skill file.
type Installed struct {
	Agent string `json:"agent"`
	Path  string `json:"path"`
	// Status is "installed", "updated" or "unchanged".
	Status string `json:"status"`
	// Note says why "all" chose it, when that is not plain.
	Note string `json:"note,omitempty"`
}

// Install writes SKILL.md for the named agents. "all" is Claude Code and
// Codex where their config directory exists (claude when neither does),
// and universal only where ~/.agents/skills already exists.
func Install(home string, agents []string, dryRun bool) ([]Installed, error) {
	notes := map[string]string{}
	if len(agents) == 0 || (len(agents) == 1 && agents[0] == "all") {
		agents = nil
		for _, name := range []string{"claude", "codex"} {
			if _, err := os.Stat(filepath.Join(home, filepath.Dir(Agents[name]))); err == nil {
				agents = append(agents, name)
			}
		}
		if len(agents) == 0 {
			agents = []string{"claude"}
		}
		if fi, err := os.Stat(filepath.Join(home, Agents["universal"])); err == nil && fi.IsDir() {
			agents = append(agents, "universal")
			notes["universal"] = "included because ~/.agents/skills exists"
		}
	}
	var out []Installed
	seen := map[string]bool{}
	for _, name := range agents {
		if seen[name] {
			continue
		}
		seen[name] = true
		dir, ok := Agents[name]
		if !ok {
			return out, errors.New("unknown agent " + name + " (claude, codex, universal or all)")
		}
		path := filepath.Join(home, dir, "linker", "SKILL.md")
		status := "installed"
		if old, err := os.ReadFile(path); err == nil {
			status = "updated"
			if string(old) == string(Content) {
				status = "unchanged"
			}
		}
		if !dryRun && status != "unchanged" {
			if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
				return out, err
			}
			if err := os.WriteFile(path, Content, 0o644); err != nil {
				return out, err
			}
		}
		out = append(out, Installed{Agent: name, Path: path, Status: status, Note: notes[name]})
	}
	return out, nil
}
