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
var Agents = map[string]string{
	"claude": filepath.Join(".claude", "skills"),
	"codex":  filepath.Join(".codex", "skills"),
}

// Installed is one written skill file.
type Installed struct {
	Agent string `json:"agent"`
	Path  string `json:"path"`
	// Status is "installed", "updated" or "unchanged".
	Status string `json:"status"`
}

// Install writes SKILL.md for the named agents ("all" = every agent whose
// config directory exists, or claude when none does).
func Install(home string, agents []string, dryRun bool) ([]Installed, error) {
	if len(agents) == 0 || (len(agents) == 1 && agents[0] == "all") {
		agents = nil
		for name, dir := range Agents {
			if _, err := os.Stat(filepath.Join(home, filepath.Dir(dir))); err == nil {
				agents = append(agents, name)
			}
		}
		if len(agents) == 0 {
			agents = []string{"claude"}
		}
	}
	var out []Installed
	for _, name := range agents {
		dir, ok := Agents[name]
		if !ok {
			return out, errors.New("unknown agent " + name + " (claude, codex or all)")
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
		out = append(out, Installed{Agent: name, Path: path, Status: status})
	}
	return out, nil
}
