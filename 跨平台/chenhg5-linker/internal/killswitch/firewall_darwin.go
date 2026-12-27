//go:build darwin

package killswitch

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
)

// PFFirewall holds the block in a pf anchor. pf is enabled with a
// reference, given back when the block is lifted, so pf stays as other
// software set it.
type PFFirewall struct {
	dir     string
	anchor  string
	enabled bool // pf enabled by this process (a token from before a restart may be stale)
	// Run is overridden by tests; nil runs pfctl.
	Run func(stdin string, args ...string) (string, error)
}

// System is this system's firewall.
func System(dir string) Firewall { return &PFFirewall{dir: dir, anchor: PFAnchor(filepath.Base(dir))} }

func (f *PFFirewall) run(stdin string, args ...string) (string, error) {
	if f.Run != nil {
		return f.Run(stdin, args...)
	}
	cmd := exec.Command("/sbin/pfctl", args...)
	cmd.Stdin = strings.NewReader(stdin)
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	err := cmd.Run()
	if err != nil {
		return out.String(), fmt.Errorf("pfctl %s: %v: %s", strings.Join(args, " "), err, strings.TrimSpace(out.String()))
	}
	return out.String(), nil
}

var pfToken = regexp.MustCompile(`(?m)^Token\s*:\s*(\d+)`)

func (f *PFFirewall) tokenPath() string { return filepath.Join(f.dir, "kill-switch.pf-token") }

func (f *PFFirewall) Apply(p Plan) error {
	rules, err := PF(p)
	if err != nil {
		return err
	}
	if _, err := f.run(rules, "-a", f.anchor, "-f", "-"); err != nil {
		return err
	}
	if f.enabled {
		return nil
	}
	// The first time in this Helper's life: enable pf with a new reference
	// (pf may be off after a restart of the computer), then give back the
	// one an earlier Helper took, if any.
	out, err := f.run("", "-E")
	if err != nil {
		return err
	}
	m := pfToken.FindStringSubmatch(out)
	if m == nil {
		return fmt.Errorf("pfctl -E: no reference token in %q", strings.TrimSpace(out))
	}
	if b, err := os.ReadFile(f.tokenPath()); err == nil && strings.TrimSpace(string(b)) != m[1] {
		_, _ = f.run("", "-X", strings.TrimSpace(string(b)))
	}
	if err := os.WriteFile(f.tokenPath(), []byte(m[1]), 0o600); err != nil {
		return err
	}
	f.enabled = true
	return nil
}

func (f *PFFirewall) Clear() error {
	var errs []string
	if _, err := f.run("", "-a", f.anchor, "-F", "all"); err != nil {
		errs = append(errs, err.Error())
	}
	if b, err := os.ReadFile(f.tokenPath()); err == nil {
		// A token from before a restart of the computer is gone already.
		_, _ = f.run("", "-X", strings.TrimSpace(string(b)))
		_ = os.Remove(f.tokenPath())
	}
	f.enabled = false
	if len(errs) > 0 {
		return fmt.Errorf("%s", strings.Join(errs, "; "))
	}
	return nil
}

// SelfNow names this process's traffic by its user (root, for the Helper).
func SelfNow() Self { return Self{UID: os.Getuid()} }
