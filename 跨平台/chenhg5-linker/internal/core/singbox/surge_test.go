package singbox

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/profile"
)

func TestCheckSurgeImportedProfiles(t *testing.T) {
	for _, name := range []string{"complete", "unsupported", "external"} {
		t.Run(name, func(t *testing.T) {
			b, err := os.ReadFile("../../profile/testdata/surge/" + name + ".conf")
			if err != nil {
				t.Fatal(err)
			}
			p, _, err := profile.FromSurge(b)
			if err != nil {
				t.Fatal(err)
			}
			r, err := p.Resolve(nil)
			if err != nil {
				t.Fatal(err)
			}
			path := filepath.Join(t.TempDir(), "ranges.json")
			if err := os.WriteFile(path, []byte(`{"version":2,"rules":[{"ip_cidr":["192.0.2.0/24"]}]}`), 0600); err != nil {
				t.Fatal(err)
			}
			files := map[string]compile.LocalRuleSet{profile.ASNRuleSetName("13335"): {Path: path, Format: "source"}}
			for _, rs := range p.RuleSets {
				files[rs.Name] = compile.LocalRuleSet{Path: path, Format: "source"}
			}
			res, err := compile.SingBox(r, compile.Options{RuleSetFiles: files})
			if err != nil {
				t.Fatal(err)
			}
			if err := New().Check(res.JSON()); err != nil {
				t.Fatalf("Surge fixture rejected by core: %v", err)
			}
		})
	}
}
