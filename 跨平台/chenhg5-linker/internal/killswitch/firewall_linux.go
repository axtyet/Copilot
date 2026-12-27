//go:build linux

package killswitch

import (
	"bytes"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

// NFTables holds the block in an nftables table, loaded with the nft tool.
type NFTables struct {
	Table string
	// Run is overridden by tests; nil runs nft.
	Run func(stdin string, args ...string) error
}

// System is this system's firewall.
func System(dir string) Firewall { return &NFTables{Table: NFTTable(filepath.Base(dir))} }

func (n *NFTables) run(stdin string, args ...string) error {
	if n.Run != nil {
		return n.Run(stdin, args...)
	}
	path, err := exec.LookPath("nft")
	if err != nil {
		return fmt.Errorf("%w: it needs nftables (the nft command)", ErrUnsupported)
	}
	cmd := exec.Command(path, args...)
	cmd.Stdin = strings.NewReader(stdin)
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("nft: %v: %s", err, strings.TrimSpace(out.String()))
	}
	return nil
}

func (n *NFTables) Apply(p Plan) error {
	rules, err := NFT(n.Table, p)
	if err != nil {
		return err
	}
	return n.run(rules, "-f", "-")
}

func (n *NFTables) Clear() error {
	// Declare, then delete: no error when there is no table.
	return n.run(fmt.Sprintf("table inet %s {}\ndelete table inet %s\n", n.Table, n.Table), "-f", "-")
}

// SelfNow names this process's traffic: its systemd service cgroup when it
// runs as one, else its user.
func SelfNow() Self {
	self := Self{UID: os.Getuid()}
	if b, err := os.ReadFile("/proc/self/cgroup"); err == nil {
		self.CgroupPath, self.CgroupLevel = serviceCgroup(string(b))
	}
	return self
}
