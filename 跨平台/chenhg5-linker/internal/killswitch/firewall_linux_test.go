//go:build linux

package killswitch

import (
	"os"
	"os/exec"
	"testing"
)

// The rulesets nft is given parse: nft -c checks without loading them.
func TestNFTRulesetParses(t *testing.T) {
	path, err := exec.LookPath("nft")
	if err != nil || os.Geteuid() != 0 {
		t.Skip("needs nft and root")
	}
	for _, p := range []Plan{
		{TUN: "tun0", Self: Self{UID: 0}},
		{Self: Self{UID: 0}},
	} {
		rules, err := NFT("linker_killswitch_test", p)
		if err != nil {
			t.Fatal(err)
		}
		n := &NFTables{Table: "linker_killswitch_test", Run: func(stdin string, args ...string) error {
			cmd := exec.Command(path, append([]string{"-c"}, args...)...)
			f, _ := os.CreateTemp(t.TempDir(), "rules")
			f.WriteString(stdin)
			f.Close()
			cmd.Args[len(cmd.Args)-1] = f.Name()
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Errorf("nft -c rejects:\n%s\n%s", rules, out)
			}
			return nil
		}}
		_ = n.Apply(p)
		_ = n.Clear()
	}
}
